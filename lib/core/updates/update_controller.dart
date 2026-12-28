import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../system/product_system_gateway.dart';
import 'app_release.dart';

enum UpdateStage {
  idle,
  checking,
  downloading,
  paused,
  verifying,
  ready,
  installing,
}

enum UpdateIssue {
  check,
  download,
  invalid,
  permission,
  install,
  busy,
  preferences,
}

class UpdateController extends ChangeNotifier {
  UpdateController({
    required this.platform,
    required this.system,
    required this.busy,
    ReleaseClient? client,
    this.support = getApplicationSupportDirectory,
    this.cache = getTemporaryDirectory,
    this.now = DateTime.now,
    this.channel = const MethodChannel('org.hohu.momentai/updates'),
  }) : client = client ?? ReleaseClient();

  final UpdatePlatform platform;
  final ProductSystemOverview Function() system;
  final bool Function() busy;
  final ReleaseClient client;
  final Future<Directory> Function() support, cache;
  final DateTime Function() now;
  final MethodChannel channel;
  bool automatic = true;
  bool direct = false;
  bool initialized = false;
  bool _disposed = false;
  bool _pauseRequested = false;
  int _sdk = 0;
  DateTime? _checked;
  String? _skip, _reminded;
  AppRelease? release;
  ReleaseStatus? status;
  UpdateStage stage = UpdateStage.idle;
  UpdateIssue? issue;
  int downloaded = 0;
  Future<void>? _loading;
  Future<void> _writes = Future.value();

  bool get available => status == ReleaseStatus.available;
  bool get showBadge => available && _skip != release?.id;
  bool get needsReminder =>
      automatic &&
      showBadge &&
      release!.important &&
      release!.id != _reminded &&
      stage == UpdateStage.idle;
  bool get working => const {
    UpdateStage.checking,
    UpdateStage.downloading,
    UpdateStage.verifying,
    UpdateStage.installing,
  }.contains(stage);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<File> _prefs() async =>
      File('${(await support()).path}/MomentAI/preferences/updates.json');
  Future<Directory> _downloads() async =>
      Directory('${(await cache()).path}/MomentAIUpdates');
  Future<void> initialize() => _loading ??= _load();

  Future<void> _load() async {
    String? cached;
    try {
      final file = await _prefs();
      if (await file.exists()) {
        final saved = jsonDecode(await file.readAsString()) as Map;
        automatic = saved['auto'] == true;
        _checked = DateTime.tryParse(saved['checked']?.toString() ?? '');
        _reminded = saved['reminded'] as String?;
        _skip = saved['skip'] as String?;
        final raw = saved['offer'];
        if (raw is String && _recent && automatic) {
          cached = raw;
        }
      }
    } catch (_) {
      // Do not initiate traffic if a previous opt-out cannot be read.
      automatic = false;
    }
    if (platform == UpdatePlatform.android) {
      try {
        final info = await channel.invokeMapMethod<String, dynamic>('info');
        direct = info?['direct'] == true;
        _sdk = info?['sdk'] as int? ?? 0;
        final folder = await _downloads();
        final installed = int.tryParse(system().buildNumber);
        if (installed != null && await folder.exists()) {
          await for (final f in folder.list(followLinks: false)) {
            final m = RegExp(
              r'^([0-9]+)-[a-f0-9]{64}\.apk(?:\.part)?$',
            ).firstMatch(f.uri.pathSegments.last);
            if (f is File &&
                m != null &&
                (f.path.endsWith('.part') || int.parse(m[1]!) <= installed)) {
              await f.delete();
            }
          }
        }
      } catch (_) {
        /* Checks still report unavailable platform information. */
      }
    }
    if (cached != null) {
      try {
        _accept(AppRelease.parse(cached, platform));
        if (showBadge) stage = await _restoreTransfer(release!);
      } on FormatException {
        _checked = null;
      }
    }
    initialized = true;
    _notify();
  }

  bool get _recent {
    final last = _checked;
    if (last == null) return false;
    final elapsed = now().toUtc().difference(last);
    return !elapsed.isNegative && elapsed < const Duration(days: 1);
  }

  Future<bool> _save() async {
    final next = _writes.then((_) async {
      final file = await _prefs();
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.part');
      await tmp.writeAsString(
        jsonEncode({
          'auto': automatic,
          'checked': _checked?.toIso8601String(),
          'skip': _skip,
          'reminded': _reminded,
          if (available && issue != UpdateIssue.check)
            'offer': release!.encode(),
        }),
        flush: true,
      );
      await tmp.rename(file.path);
    });
    _writes = next.catchError((Object _) {});
    try {
      await next;
      return true;
    } catch (_) {
      issue = UpdateIssue.preferences;
      _notify();
      return false;
    }
  }

  Future<void> setAutomatic(bool value) async {
    await initialize();
    final prior = automatic;
    if (issue == UpdateIssue.preferences) issue = null;
    automatic = value;
    _notify();
    if (!await _save() && automatic == value) {
      automatic = prior;
      _notify();
    }
  }

  Future<void> dismiss({bool skip = false}) async {
    _reminded = release?.id;
    if (skip) {
      _skip = release?.id;
      if (stage == UpdateStage.paused) {
        // Release the check action but keep the partial file for a manual retry.
        stage = UpdateStage.idle;
        downloaded = 0;
      }
    }
    _notify();
    await _save();
  }

  void _accept(AppRelease next) {
    final current = system();
    status = next.compare(current.appVersion, current.buildNumber, _sdk);
    release = next;
  }

  Future<File> _package(AppRelease item) async =>
      File('${(await _downloads()).path}/${item.build}-${item.sha256Hex}.apk');

  // A file in the cache is never proof of verification. A complete one can
  // be checked again without going online, even after a process restart.
  Future<UpdateStage> _restoreTransfer(AppRelease item) async {
    downloaded = 0;
    if (direct && available) {
      try {
        final file = await _package(item);
        final length = await file.exists() ? await file.length() : 0;
        if (length > 0 && length <= item.bytes) downloaded = length;
      } on Exception {
        // The OS may have reclaimed the cache.
      }
    }
    return downloaded == 0 ? UpdateStage.idle : UpdateStage.paused;
  }

  Future<void> check({bool manual = false}) async {
    await initialize();
    if (_disposed || working) return;
    if (!manual &&
        (!automatic || _recent || busy() || stage != UpdateStage.idle)) {
      return;
    }
    if (busy()) {
      issue = UpdateIssue.busy;
      _notify();
      return;
    }
    final previous = release;
    var nextStage = stage;
    stage = UpdateStage.checking;
    issue = null;
    _notify();
    try {
      _checked = now().toUtc();
      final item = await client
          .latest(platform)
          .timeout(const Duration(seconds: 30));
      if (_disposed) return;
      _accept(item);
      if (manual) _reminded = item.id;
      final verified =
          nextStage == UpdateStage.ready &&
          previous?.id == item.id &&
          previous?.bytes == item.bytes &&
          previous?.sha256Hex == item.sha256Hex;
      if (manual || showBadge) {
        nextStage = await _restoreTransfer(item);
        if (verified && downloaded == item.bytes && downloaded > 0) {
          nextStage = UpdateStage.ready;
        }
      } else {
        nextStage = UpdateStage.idle;
        downloaded = 0;
      }
    } catch (_) {
      // An offline refresh must not discard an existing pause or verified APK.
      if (nextStage == UpdateStage.idle) {
        status = null;
        release = null;
        downloaded = 0;
      }
      issue = UpdateIssue.check;
    } finally {
      stage = nextStage;
      await _save();
      _notify();
    }
  }

  void pause() {
    if (stage != UpdateStage.downloading) return;
    _pauseRequested = true;
    client.pause();
  }

  Future<void> _discardInvalid(AppRelease item) async {
    try {
      final file = await _package(item);
      if (await file.exists()) await file.delete();
    } on Exception {
      // The platform cache may be unavailable. Every retry must verify again.
    }
  }

  Future<void> download() async {
    final item = release;
    if (!available ||
        !direct ||
        item == null ||
        working ||
        stage == UpdateStage.ready ||
        _disposed) {
      return;
    }
    if (busy()) {
      issue = UpdateIssue.busy;
      _notify();
      return;
    }
    issue = null;
    if (stage != UpdateStage.paused) downloaded = 0;
    _pauseRequested = false;
    stage = UpdateStage.downloading;
    _notify();
    try {
      final file = await _package(item);
      if (_disposed) return;
      if (_pauseRequested) throw const DownloadPaused();
      var last = -1;
      await client.download(item, file, (bytes) {
        downloaded = bytes;
        stage = bytes == item.bytes
            ? UpdateStage.verifying
            : UpdateStage.downloading;
        final step = bytes * 200 ~/ item.bytes;
        if (step != last) {
          last = step;
          _notify();
        }
      });
      if (_disposed) return;
      if (_pauseRequested) throw const DownloadPaused();
      await channel.invokeMethod<void>('verify', item.packageInfo);
      stage = UpdateStage.ready;
    } on DownloadPaused {
      stage = UpdateStage.paused;
    } catch (error) {
      final invalid =
          error is InvalidPackage ||
          error is PlatformException && error.code == 'invalid';
      // Keep retries blocked until cleanup can no longer delete the next file.
      if (invalid) {
        await _discardInvalid(item);
        downloaded = 0;
      }
      stage = invalid ? UpdateStage.idle : await _restoreTransfer(item);
      issue = invalid ? UpdateIssue.invalid : UpdateIssue.download;
    }
    _notify();
  }

  Future<void> refreshInstallPermission() async {
    if (_disposed ||
        !direct ||
        stage != UpdateStage.ready ||
        issue != UpdateIssue.permission) {
      return;
    }
    final item = release;
    try {
      final allowed = await channel.invokeMethod<bool>('canInstall');
      if (allowed == true &&
          !_disposed &&
          stage == UpdateStage.ready &&
          issue == UpdateIssue.permission &&
          release == item) {
        issue = null;
        _notify();
      }
    } on PlatformException {
      // The next explicit install always rechecks permission.
    }
  }

  Future<void> install() async {
    if (stage != UpdateStage.ready || !direct || _disposed) return;
    if (busy()) {
      issue = UpdateIssue.busy;
      _notify();
      return;
    }
    stage = UpdateStage.installing;
    issue = null;
    _notify();
    try {
      await channel.invokeMethod<void>('install', release!.packageInfo);
    } on PlatformException catch (error) {
      issue = switch (error.code) {
        'invalid' => UpdateIssue.invalid,
        'busy' => UpdateIssue.busy,
        'permission' => UpdateIssue.permission,
        'unreadable' => UpdateIssue.download,
        _ => UpdateIssue.install,
      };
    } catch (_) {
      issue = UpdateIssue.install;
    }
    if (issue == UpdateIssue.invalid) {
      await _discardInvalid(release!);
      downloaded = 0;
    }
    stage = switch (issue) {
      UpdateIssue.invalid => UpdateStage.idle,
      UpdateIssue.download => await _restoreTransfer(release!),
      _ => UpdateStage.ready,
    };
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    client.pause();
    super.dispose();
  }
}
