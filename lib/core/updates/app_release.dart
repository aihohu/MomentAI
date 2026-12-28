import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

enum UpdatePlatform { android, ios }

enum ReleaseStatus { available, current, ahead, incompatible }

class AppRelease {
  AppRelease._(
    this.platform,
    this.version,
    this.important,
    this.notes,
    this.build,
    this.minSdk,
    this.apk,
    this.bytes,
    this.sha256Hex,
  );

  final UpdatePlatform platform;
  final String version;
  final bool important;
  final Map<String, List<String>> notes;
  final int build, minSdk, bytes;
  final Uri? apk;
  final String sha256Hex;

  String get id => '${platform.name}-$version-$build';

  Map<String, Object> get packageInfo => {
    'version': version,
    'build': build,
    'sha256': sha256Hex,
  };

  String encode() => jsonEncode({
    'schemaVersion': 1,
    'platform': platform.name,
    'version': version,
    'priority': important ? 'important' : 'normal',
    'releaseNotes': notes,
    if (platform == UpdatePlatform.ios)
      'appId': '6800544272'
    else ...{
      'buildNumber': build,
      'minSdk': minSdk,
      'download': {
        'abi': 'arm64-v8a',
        'url': apk.toString(),
        'size': bytes,
        'sha256': sha256Hex,
      },
    },
  });

  factory AppRelease.parse(String raw, UpdatePlatform expected) {
    final data = jsonDecode(raw);
    if (data is! Map ||
        data['schemaVersion'] != 1 ||
        data['platform'] != expected.name ||
        !const ['important', 'normal'].contains(data['priority'])) {
      throw const FormatException('Unsupported release');
    }
    final version = data['version'];
    if (version is! String) throw const FormatException();
    _parts(version);
    final translations = data['releaseNotes'];
    final notes = <String, List<String>>{};
    for (final locale in ['zh-CN', 'en']) {
      final lines = translations is Map ? translations[locale] : null;
      if (lines is! List ||
          lines.isEmpty ||
          lines.length > 16 ||
          lines.any(
            (v) => v is! String || v.trim().isEmpty || v.length > 512,
          )) {
        throw const FormatException('Invalid release notes');
      }
      notes[locale] = List<String>.from(lines);
    }
    final priority = data['priority'] == 'important';
    if (expected == UpdatePlatform.ios) {
      if (data['appId'] != '6800544272') throw const FormatException();
      return AppRelease._(
        expected,
        version,
        priority,
        notes,
        0,
        0,
        null,
        0,
        '',
      );
    }
    final file = data['download'];
    final url =
        'https://mdl.hohux.com/android/$version/MomentAI-$version-android-arm64.apk';
    if (file is! Map ||
        file['abi'] != 'arm64-v8a' ||
        file['url'] != url ||
        file['sha256'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(file['sha256']) ||
        file['size'] is! int ||
        file['size'] <= 0 ||
        file['size'] > 512 * 1024 * 1024 ||
        data['minSdk'] is! int ||
        data['minSdk'] < 24 ||
        data['buildNumber'] is! int ||
        data['buildNumber'] <= 0 ||
        data['buildNumber'] > 2100000000) {
      throw const FormatException('Invalid APK');
    }
    return AppRelease._(
      expected,
      version,
      priority,
      notes,
      data['buildNumber'],
      data['minSdk'],
      Uri.parse(url),
      file['size'],
      file['sha256'],
    );
  }

  static List<int> _parts(String name) {
    if (!RegExp(r'^(0|[1-9]\d{0,5})(\.(0|[1-9]\d{0,5})){2}$').hasMatch(name)) {
      throw const FormatException('Invalid app version');
    }
    return name.split('.').map(int.parse).toList();
  }

  ReleaseStatus compare(String installed, String buildNumber, int sdk) {
    final remote = _parts(version);
    final local = _parts(installed);
    var order = 0;
    for (var i = 0; i < 3 && order == 0; i++) {
      order = remote[i].compareTo(local[i]);
    }
    if (platform == UpdatePlatform.android) {
      final code = int.tryParse(buildNumber);
      if (code == null || code <= 0 || sdk <= 0) throw const FormatException();
      if (order != 0 && order != build.compareTo(code)) {
        throw const FormatException('Inconsistent version code');
      }
      order = build.compareTo(code);
    }
    if (order < 0) return ReleaseStatus.ahead;
    if (order == 0) return ReleaseStatus.current;
    if (sdk < minSdk) return ReleaseStatus.incompatible;
    return ReleaseStatus.available;
  }
}

class InvalidPackage implements Exception {
  const InvalidPackage();
}

class DownloadPaused implements Exception {
  const DownloadPaused();
}

class _UnexpectedResponse extends HttpException {
  const _UnexpectedResponse() : super('Unexpected download response');
}

/// One transfer at a time. Only the exact versioned APK URL from AppRelease is used.
class ReleaseClient {
  ReleaseClient({HttpClient Function()? client})
    : _client = client ?? HttpClient.new;
  final HttpClient Function() _client;
  static const _timeout = Duration(seconds: 18);
  static const _readTimeout = Duration(seconds: 30);
  HttpClient? _transfer;
  bool _active = false;
  bool _paused = false;

  Future<AppRelease> latest(UpdatePlatform platform) async {
    final http = _client()..connectionTimeout = _timeout;
    try {
      final url = Uri.https(
        'moment.hohu.org',
        '/app/${platform.name}/stable.json',
      );
      final request = await http.getUrl(url).timeout(_timeout);
      request.followRedirects = false;
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw const HttpException('Release unavailable');
      }
      final bytes = <int>[];
      await for (final part in response.timeout(_timeout)) {
        if (bytes.length + part.length > 65536) throw const FormatException();
        bytes.addAll(part);
      }
      return AppRelease.parse(utf8.decode(bytes), platform);
    } finally {
      http.close(force: true);
    }
  }

  void pause() {
    _paused = true;
    _transfer?.close(force: true);
  }

  HttpClient _newTransfer() => _client()
    ..connectionTimeout = _timeout
    ..autoUncompress = false;

  Future<(HttpClientResponse, int)> _request(
    AppRelease item,
    int offset,
  ) async {
    if (_paused) throw const DownloadPaused();
    final http = _transfer = _newTransfer();
    final req = await http.getUrl(item.apk!).timeout(_timeout);
    req.followRedirects = false;
    req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (offset > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
    final response = await req.close().timeout(_timeout);
    if (_paused) throw const DownloadPaused();
    final status = response.statusCode;
    final partial = status == HttpStatus.partialContent;
    final start = status == HttpStatus.ok ? 0 : offset;
    final length = response.contentLength;
    final rangeMatches =
        partial &&
        response.headers.value(HttpHeaders.contentRangeHeader) ==
            'bytes $start-${item.bytes - 1}/${item.bytes}';
    if ((status == HttpStatus.ok || rangeMatches) &&
        (length < 0 || length == item.bytes - start)) {
      return (response, start);
    }
    if (offset > 0 &&
        (partial || status == HttpStatus.requestedRangeNotSatisfiable)) {
      // A rejected range must not trap every future attempt at the same offset.
      // Close the unread response and try the original URL once without Range.
      http.close(force: true);
      return _request(item, 0);
    }
    throw const _UnexpectedResponse();
  }

  // A 200 response to a Range request already contains a fresh prefix. Keep
  // the old one only if the replacement is interrupted before catching up.
  Future<bool> _receive(
    AppRelease item,
    File file,
    int saved,
    void Function(int) progress,
  ) async {
    final (response, start) = await _request(item, saved);
    if (_paused) throw const DownloadPaused();
    final replacing = saved > 0 && start == 0;
    final target = replacing ? File('${file.path}.part') : file;
    final writer = await target.open(
      mode: start == 0 ? FileMode.write : FileMode.append,
    );
    var offset = start;
    try {
      await for (final chunk in response.timeout(_readTimeout)) {
        if (_paused) throw const DownloadPaused();
        if (offset + chunk.length > item.bytes) throw const InvalidPackage();
        await writer.writeFrom(chunk);
        offset += chunk.length;
        if (offset > saved) progress(offset);
      }
    } finally {
      await writer.close();
      if (replacing) {
        if (offset >= saved) {
          await target.rename(file.path);
        } else {
          await target.delete();
        }
      }
    }
    if (offset != item.bytes) throw const HttpException('Incomplete download');
    return start > 0;
  }

  Future<void> download(
    AppRelease release,
    File file,
    void Function(int) progress,
  ) async {
    if (_active) throw StateError('Download in progress');
    _active = true;
    _paused = false;
    var retried = false;
    var repaired = false;
    try {
      await file.parent.create(recursive: true);
      while (true) {
        if (_paused) throw const DownloadPaused();
        var saved = await file.exists() ? await file.length() : 0;
        if (saved > release.bytes) {
          await file.delete();
          saved = 0;
        }
        progress(saved);
        var reused = saved > 0;
        if (saved < release.bytes) {
          try {
            reused = await _receive(release, file, saved, progress);
          } on Exception catch (error) {
            if (_paused) throw const DownloadPaused();
            if (retried ||
                error is _UnexpectedResponse ||
                (error is! TimeoutException &&
                    error is! SocketException &&
                    error is! HttpException)) {
              rethrow;
            }
            // Never loop on a server which ignores Range and stops early.
            if (error is HttpException &&
                saved > 0 &&
                await file.length() <= saved) {
              rethrow;
            }
            retried = true;
            continue;
          } finally {
            _transfer?.close(force: true);
            _transfer = null;
          }
        }
        if (_paused) throw const DownloadPaused();
        final digest = await sha256.bind(file.openRead()).first;
        if (digest.toString() == release.sha256Hex &&
            await file.length() == release.bytes) {
          return;
        }
        // A stale prefix can poison a valid 206. Repair only once, and never
        // retry a corrupt fresh response or a native signature rejection.
        if (!reused || repaired) throw const InvalidPackage();
        await file.delete();
        repaired = true;
      }
    } on InvalidPackage {
      if (await file.exists()) await file.delete();
      rethrow;
    } finally {
      _active = false;
    }
  }
}
