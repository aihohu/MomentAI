import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/core/updates/app_release.dart';
import 'package:momentai/core/updates/update_controller.dart';

const _android = UpdatePlatform.android;
const _ios = UpdatePlatform.ios;
const _version = '0.2.10';
const _bytes = [3, 5, 8, 9];

Map<String, dynamic> _feed(UpdatePlatform platform) => {
  'schemaVersion': 1,
  'platform': platform.name,
  'version': _version,
  'priority': 'important',
  'releaseNotes': {
    'zh-CN': ['改进录音'],
    'en': ['Recording improvements'],
  },
  if (platform == _ios)
    'appId': '6800544272'
  else ...{
    'buildNumber': 23,
    'minSdk': 26,
    'download': {
      'abi': 'arm64-v8a',
      'url':
          'https://mdl.hohux.com/android/$_version/MomentAI-$_version-android-arm64.apk',
      'size': _bytes.length,
      'sha256': sha256.convert(_bytes).toString(),
    },
  },
};

AppRelease _item(UpdatePlatform platform) =>
    AppRelease.parse(jsonEncode(_feed(platform)), platform);

class _Headers extends Fake implements HttpHeaders {
  final values = <String, String>{};
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) =>
      values[name] = value.toString();
  @override
  String? value(String name) => values[name];
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, List<int> data, {int? declaredLength})
    : contentLength = declaredLength ?? data.length,
      super(Stream.value(data));
  @override
  final int statusCode;
  @override
  final int contentLength;
  @override
  final headers = _Headers();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.result);
  final _Response result;
  @override
  final headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async => result;
}

class _Http extends Fake implements HttpClient {
  _Http(_Response response) : request = _Request(response);
  final _Request request;
  Uri? uri;
  @override
  Duration? connectionTimeout;
  @override
  bool autoUncompress = true;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    uri = url;
    return request;
  }

  @override
  void close({bool force = false}) {}
}

class _Client extends ReleaseClient {
  int checks = 0;
  bool fail = false;
  bool pauseAfterPrefix = false;
  bool disconnect = false;
  AppRelease? next;
  @override
  Future<AppRelease> latest(UpdatePlatform platform) async {
    checks++;
    if (fail) throw const HttpException('Unavailable');
    return next ?? _item(platform);
  }

  @override
  Future<void> download(
    AppRelease release,
    File file,
    void Function(int) progress,
  ) async {
    await file.parent.create(recursive: true);
    if (pauseAfterPrefix || disconnect) {
      await file.writeAsBytes(_bytes.sublist(0, 2));
      progress(2);
      if (disconnect) throw const SocketException("offline");
      throw const DownloadPaused();
    }
    await file.writeAsBytes(_bytes);
    progress(_bytes.length);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.hohu.momentai/updates');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late _Client client;
  late DateTime time;
  late bool busy, direct, allowed;
  late List<String> calls;
  String? reject;
  late Future<Directory> Function() cache;
  UpdateController controller([UpdatePlatform platform = _android]) {
    final c = UpdateController(
      platform: platform,
      client: client,
      busy: () => busy,
      now: () => time,
      support: () async => root,
      cache: () => cache(),
      system: () => ProductSystemOverview.fromMap({
        'appVersion': '0.2.2',
        'buildNumber': '15',
      }),
    );
    addTearDown(c.dispose);
    return c;
  }

  setUp(() async {
    time = DateTime.utc(2026, 1, 1);
    root = await Directory.systemTemp.createTemp('update-test-');
    client = _Client();
    cache = () async => root;
    calls = [];
    busy = false;
    direct = true;
    allowed = false;
    reject = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'info') return {'direct': direct, 'sdk': 34};
      if (call.method == 'canInstall') return allowed;
      if (reject != null) throw PlatformException(code: reject!);
      return null;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });

  test('compare numeric versions independently and never downgrade', () {
    final a = _item(_android);
    expect(a.compare('0.2.9', '22', 26), ReleaseStatus.available);
    expect(a.compare('0.2.10', '22', 26), ReleaseStatus.available);
    expect(a.compare('0.2.10', '23', 26), ReleaseStatus.current);
    expect(a.compare('0.2.11', '24', 26), ReleaseStatus.ahead);
    expect(a.compare('0.2.9', '22', 25), ReleaseStatus.incompatible);
    expect(() => a.compare('0.2.9', '24', 33), throwsFormatException);
    expect(_item(_ios).compare('0.2.10', '1', 0), ReleaseStatus.current);
    expect(_item(_ios).compare('0.2.9', '100', 0), ReleaseStatus.available);
  });
  test(
    'reject unknown channels, arbitrary destinations and invalid packages',
    () {
      for (final change in [
        {'url': 'https://example.org/file.apk'},
        {'sha256': 'abc'},
        {'size': 0},
        {'abi': 'x86'},
      ]) {
        final input = _feed(_android);
        (input['download'] as Map).addAll(change);
        expect(
          () => AppRelease.parse(jsonEncode(input), _android),
          throwsFormatException,
        );
      }
      expect(
        () => AppRelease.parse(_item(_ios).encode(), _android),
        throwsFormatException,
      );
      final input = _feed(_ios)..['appId'] = '0';
      expect(
        () => AppRelease.parse(jsonEncode(input), _ios),
        throwsFormatException,
      );
    },
  );
  test(
    'request is platform-only, redirects and oversized responses are rejected',
    () async {
      final http = _Http(_Response(200, utf8.encode(_item(_ios).encode())));
      await ReleaseClient(client: () => http).latest(_ios);
      expect(
        http.uri.toString(),
        'https://moment.hohu.org/app/ios/stable.json',
      );
      expect(http.request.followRedirects, isFalse);
      for (final response in [
        _Response(301, []),
        _Response(200, List.filled(65537, 32)),
      ]) {
        await expectLater(
          ReleaseClient(client: () => _Http(response)).latest(_ios),
          throwsA(anyOf(isA<HttpException>(), isA<FormatException>())),
        );
      }
    },
  );
  test(
    'resume from verified range or restart if CDN returns a full file',
    () async {
      final file = File('${root.path}/update.apk');
      for (final code in [206, 200]) {
        await file.writeAsBytes(_bytes.take(2).toList());
        final response = _Response(
          code,
          code == 206 ? _bytes.sublist(2) : _bytes,
        );
        response.headers.set('content-range', 'bytes 2-3/4');
        final http = _Http(response);
        await ReleaseClient(
          client: () => http,
        ).download(_item(_android), file, (_) {});
        expect(http.request.followRedirects, isFalse);
        expect(http.request.headers.value('range'), 'bytes=2-');
        expect(await file.readAsBytes(), _bytes);
      }
    },
  );
  test(
    'rejected or inconsistent resume retries once without a range',
    () async {
      final file = File('${root.path}/update.apk');
      for (final rejected in [
        _Response(416, []),
        _Response(206, [5, 8, 9])..headers.set('content-range', 'bytes 1-3/4'),
        _Response(206, [8])..headers.set('content-range', 'bytes 2-3/4'),
      ]) {
        await file.writeAsBytes(_bytes.sublist(0, 2));
        final resume = _Http(rejected);
        final restart = _Http(_Response(200, _bytes));
        final requests = [resume, restart];
        final transfer = ReleaseClient(client: () => requests.removeAt(0));
        final progress = <int>[];
        await transfer.download(_item(_android), file, progress.add);
        expect(progress.first, 2);
        expect(progress.last, _bytes.length);
        expect(resume.request.headers.value('range'), 'bytes=2-');
        expect(restart.request.headers.value('range'), isNull);
        expect(restart.uri, resume.uri);
        expect(restart.request.followRedirects, isFalse);
        expect(await file.readAsBytes(), _bytes);
      }
    },
  );

  test(
    'failed full retry keeps the saved prefix for the next resume',
    () async {
      final file = File('${root.path}/update.apk');
      final prefix = _bytes.sublist(0, 2);
      for (final failure in [
        _Response(416, []),
        _Response(302, []),
        _Response(200, [7], declaredLength: -1),
      ]) {
        await file.writeAsBytes(prefix);
        final requests = [_Http(_Response(416, [])), _Http(failure)];
        final transfer = ReleaseClient(client: () => requests.removeAt(0));
        await expectLater(
          transfer.download(_item(_android), file, (_) {}),
          throwsA(isA<HttpException>()),
        );
        expect(requests, isEmpty);
        expect(await file.readAsBytes(), prefix);
        final valid = _Response(206, _bytes.sublist(2))
          ..headers.set('content-range', 'bytes 2-3/4');
        final retry = _Http(valid);
        await ReleaseClient(
          client: () => retry,
        ).download(_item(_android), file, (_) {});
        expect(retry.request.headers.value('range'), 'bytes=2-');
        expect(await file.readAsBytes(), _bytes);
      }
    },
  );

  test(
    'a full response replaces a stale prefix without a second request',
    () async {
      final file = File('${root.path}/update.apk');
      await file.writeAsBytes([0, 0]);
      final requests = [_Http(_Response(200, _bytes))];
      await ReleaseClient(
        client: () => requests.removeAt(0),
      ).download(_item(_android), file, (_) {});
      expect(requests, isEmpty);
      expect(await file.readAsBytes(), _bytes);
    },
  );

  test(
    'repair a corrupt cached or resumed file once from the original URL',
    () async {
      final file = File('${root.path}/update.apk');
      for (final length in [2, 4]) {
        await file.writeAsBytes(List.filled(length, 0));
        final clean = _Http(_Response(200, _bytes));
        final requests = [
          if (length == 2)
            _Http(
              _Response(206, [8, 9])
                ..headers.set('content-range', 'bytes 2-3/4'),
            ),
          clean,
        ];
        await ReleaseClient(
          client: () => requests.removeAt(0),
        ).download(_item(_android), file, (_) {});
        expect(requests, isEmpty);
        expect(clean.request.headers.value('range'), isNull);
        expect(clean.uri, _item(_android).apk);
        expect(await file.readAsBytes(), _bytes);
      }
    },
  );

  test('a truncated response resumes from disk and respects pause', () async {
    final file = File('${root.path}/update.apk');
    final resume = _Http(
      _Response(206, [8, 9])..headers.set('content-range', 'bytes 2-3/4'),
    );
    final requests = [
      _Http(_Response(200, [3, 5], declaredLength: 4)),
      resume,
    ];
    final transfer = ReleaseClient(client: () => requests.removeAt(0));
    await transfer.download(_item(_android), file, (_) {});
    expect(resume.request.headers.value('range'), 'bytes=2-');
    expect(await file.readAsBytes(), _bytes);
    await file.delete();
    requests.add(_Http(_Response(200, [3, 5], declaredLength: 4)));
    await expectLater(
      transfer.download(_item(_android), file, (n) {
        if (n == 2) transfer.pause();
      }),
      throwsA(isA<DownloadPaused>()),
    );
    expect(await file.readAsBytes(), [3, 5]);
  });

  test(
    'repeated interruption stops and preserves the last received bytes',
    () async {
      final file = File('${root.path}/update.apk');
      final requests = [
        _Http(_Response(200, [3, 5], declaredLength: 4)),
        _Http(
          _Response(206, [8], declaredLength: 2)
            ..headers.set('content-range', 'bytes 2-3/4'),
        ),
      ];
      await expectLater(
        ReleaseClient(
          client: () => requests.removeAt(0),
        ).download(_item(_android), file, (_) {}),
        throwsA(isA<HttpException>()),
      );
      expect(await file.readAsBytes(), [3, 5, 8]);
    },
  );

  test(
    'pause, invalid offset, and checksum failure never admit corrupt bytes',
    () async {
      final file = File('${root.path}/update.apk');
      final c = ReleaseClient(client: () => _Http(_Response(200, _bytes)));
      await expectLater(
        c.download(_item(_android), file, (_) => c.pause()),
        throwsA(isA<DownloadPaused>()),
      );
      await file.writeAsBytes([1, 2]);
      final wrong = ReleaseClient(client: () => _Http(_Response(206, [8, 9])));
      await expectLater(
        wrong.download(_item(_android), file, (_) {}),
        throwsA(isA<HttpException>()),
      );
      expect(await file.readAsBytes(), [1, 2]);
      final corrupt = [
        _Http(_Response(200, [1, 2, 8, 9])),
      ];
      final bad = ReleaseClient(client: () => corrupt.removeAt(0));
      await expectLater(
        bad.download(_item(_android), file, (_) {}),
        throwsA(isA<InvalidPackage>()),
      );
      expect(await file.exists(), isFalse);
    },
  );
  test(
    'first launch, parallel checks, restart, opt-out and explicit check',
    () async {
      final c = controller();
      await Future.wait([c.check(), c.check()]);
      expect(c.automatic, isTrue);
      expect(c.needsReminder, isTrue);
      await c.dismiss();
      time = time.add(const Duration(hours: 23));
      final next = controller();
      await next.check();
      expect(client.checks, 1);
      expect(next.showBadge, isTrue);
      expect(next.needsReminder, isFalse);
      time = time.add(const Duration(hours: 1));
      await next.check();
      expect(client.checks, 2);
      await next.setAutomatic(false);
      time = time.add(const Duration(days: 3));
      final disabled = controller();
      await disabled.check();
      expect(disabled.automatic, isFalse);
      expect(client.checks, 2);
      await disabled.check(manual: true);
      expect(client.checks, 3);
      expect(disabled.available, isTrue);
      expect(disabled.needsReminder, isFalse);
    },
  );
  test(
    'busy workflows suppress checks and errors never report current',
    () async {
      final c = controller(_ios);
      busy = true;
      await c.check();
      expect(client.checks, 0);
      busy = false;
      client.fail = true;
      await c.check();
      expect(c.issue, UpdateIssue.check);
      expect(c.status, isNull);
      await c.check();
      expect(client.checks, 1);
      await c.setAutomatic(false);
      expect(c.issue, UpdateIssue.check);
      client.fail = false;
      await c.check(manual: true);
      expect(c.available, isTrue);
      await c.dismiss(skip: true);
      expect(c.showBadge, isFalse);
      await c.check(manual: true);
      expect(c.available, isTrue);
      expect(c.showBadge, isFalse);
      expect(client.checks, 3);
      expect(calls, isEmpty);
    },
  );
  test(
    'pause while opening the cache prevents the transfer and verification',
    () async {
      final c = controller();
      await c.check();
      final pending = c.download();
      c.pause();
      await pending;
      expect(c.stage, UpdateStage.paused);
      expect(calls, ['info']);
      await c.download();
      expect(c.stage, UpdateStage.ready);
      expect(calls, ['info', 'verify']);
    },
  );

  test(
    'manual refresh keeps a matching transfer and resets a replacement',
    () async {
      final c = controller();
      await c.check();
      client.pauseAfterPrefix = true;
      await c.download();
      time = time.add(const Duration(days: 1));
      await c.check();
      expect(client.checks, 1);
      await c.check(manual: true);
      expect(c.stage, UpdateStage.paused);
      expect(c.downloaded, 2);
      client.pauseAfterPrefix = false;
      final resumed = c.download();
      expect(c.downloaded, 2);
      await resumed;
      time = time.add(const Duration(days: 1));
      await c.check();
      expect(client.checks, 2);
      await c.check(manual: true);
      expect(c.stage, UpdateStage.ready);
      expect(c.downloaded, _bytes.length);
      client.fail = true;
      await c.check(manual: true);
      expect(c.issue, UpdateIssue.check);
      expect(c.stage, UpdateStage.ready);
      expect(c.downloaded, _bytes.length);
      client.fail = false;
      final replacement = _feed(_android);
      (replacement['download'] as Map)['sha256'] = 'f' * 64;
      client.next = AppRelease.parse(jsonEncode(replacement), _android);
      await c.check(manual: true);
      expect(c.stage, UpdateStage.idle);
      expect(c.downloaded, 0);
      await c.install();
      expect(calls, ['info', 'verify']);
    },
  );

  test(
    'interruption keeps progress across restart and cache eviction',
    () async {
      final c = controller();
      await c.check();
      client.disconnect = true;
      await c.download();
      expect(c.stage, UpdateStage.paused);
      expect(c.downloaded, 2);
      expect(c.issue, UpdateIssue.download);
      final next = controller();
      await next.initialize();
      expect(next.stage, UpdateStage.paused);
      expect(next.downloaded, 2);
      await Directory('${root.path}/MomentAIUpdates').delete(recursive: true);
      await next.check(manual: true);
      expect(next.stage, UpdateStage.idle);
      expect(next.downloaded, 0);
      expect(calls, ['info', 'info']);
    },
  );

  test(
    'native read errors permit rechecking but never installing an unchecked APK',
    () async {
      final c = controller();
      await c.check();
      reject = 'unreadable';
      await c.download();
      expect(c.stage, UpdateStage.paused);
      expect(c.downloaded, _bytes.length);
      await c.install();
      expect(calls, ['info', 'verify']);
      reject = null;
      await c.download();
      expect(c.stage, UpdateStage.ready);
      reject = 'unreadable';
      await c.install();
      expect(c.stage, UpdateStage.paused);
      expect(c.downloaded, _bytes.length);
      await c.install();
      expect(calls, ['info', 'verify', 'verify', 'install']);
    },
  );

  test('a rejected package is cleaned up before a retry can start', () async {
    final c = controller();
    await c.check();
    final cleaning = Completer<void>();
    final cleanup = Completer<Directory>();
    var opens = 0;
    cache = () async {
      if (++opens != 2) return root;
      cleaning.complete();
      return cleanup.future;
    };
    reject = 'invalid';
    final first = c.download();
    await cleaning.future.timeout(const Duration(seconds: 5));
    reject = null;
    final retry = c.download();
    final blocked = c.working;
    cleanup.complete(root);
    await Future.wait([first, retry]);
    expect(blocked, isTrue);
    expect(calls, ['info', 'verify']);
    expect(c.issue, UpdateIssue.invalid);
    expect(c.downloaded, 0);
    await c.download();
    expect(c.stage, UpdateStage.ready);
  });

  test('cache unavailability during cleanup does not block retries', () async {
    final c = controller();
    await c.check();
    var opens = 0;
    cache = () async {
      if (++opens == 2) throw PlatformException(code: 'unavailable');
      return root;
    };
    reject = 'invalid';
    await c.download();
    expect(c.stage, UpdateStage.idle);
    expect(c.issue, UpdateIssue.invalid);
    reject = null;
    await c.download();
    expect(c.stage, UpdateStage.ready);
  });

  test('skipping a paused update allows daily and manual checks', () async {
    final c = controller();
    await c.check();
    final pending = c.download();
    c.pause();
    await pending;
    await c.dismiss();
    expect(c.stage, UpdateStage.paused);
    await c.dismiss(skip: true);
    expect(c.stage, UpdateStage.idle);
    expect(c.showBadge, isFalse);
    expect(c.downloaded, 0);
    time = time.add(const Duration(days: 1));
    await c.check();
    expect(client.checks, 2);
    expect(c.showBadge, isFalse);
    await c.check(manual: true);
    expect(client.checks, 3);
    expect(c.available, isTrue);
    expect(calls, ['info']);
  });

  test('corrupt preferences do not override a possible opt-out', () async {
    final prefs = File('${root.path}/MomentAI/preferences/updates.json');
    await prefs.parent.create(recursive: true);
    await prefs.writeAsString('{');
    final c = controller();
    await c.check();
    expect(c.automatic, isFalse);
    expect(client.checks, 0);
    await c.setAutomatic(true);
    await c.check();
    expect(client.checks, 1);
  });

  test(
    'permission refresh updates the action without opening the installer',
    () async {
      final c = controller();
      await c.check();
      await c.download();
      reject = 'permission';
      await c.install();
      await c.refreshInstallPermission();
      expect(c.issue, UpdateIssue.permission);
      allowed = true;
      await c.refreshInstallPermission();
      expect(c.issue, isNull);
      expect(c.stage, UpdateStage.ready);
      expect(calls, ['info', 'verify', 'install', 'canInstall', 'canInstall']);
    },
  );

  test('a complete cache on restart needs verification again', () async {
    final c = controller();
    await c.check();
    await c.download();
    final next = controller();
    await next.initialize();
    expect(next.stage, UpdateStage.paused);
    expect(next.downloaded, _bytes.length);
    await next.install();
    expect(calls, ['info', 'verify', 'info']);
    await next.download();
    expect(calls.last, 'verify');
    expect(next.stage, UpdateStage.ready);
  });

  test('non-direct builds do not invoke the installer', () async {
    direct = false;
    final c = controller();
    await c.check();
    await c.download();
    await c.install();
    expect(calls, ['info']);
  });
  test(
    'download requires verification, then an explicit install and permission retry',
    () async {
      final c = controller();
      await c.check();
      reject = 'invalid';
      await c.download();
      expect(c.issue, UpdateIssue.invalid);
      await c.install();
      expect(calls, ['info', 'verify']);
      reject = null;
      await c.download();
      expect(c.stage, UpdateStage.ready);
      busy = true;
      await c.install();
      expect(c.issue, UpdateIssue.busy);
      busy = false;
      reject = 'permission';
      await c.install();
      expect(c.issue, UpdateIssue.permission);
      expect(c.stage, UpdateStage.ready);
      reject = null;
      await c.install();
      expect(calls, ['info', 'verify', 'verify', 'install', 'install']);
    },
  );
}
