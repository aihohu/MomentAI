import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/asr/bailian_task.dart';
import 'package:momentai/core/asr/speech_usage.dart';
import 'package:momentai/core/session/recording_ports.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/timeline/transcription_gap.dart';
import 'package:momentai/domain/transcript/transcript_segment.dart';

class _Store implements CloudRecordingPort {
  final switches = <(String, bool)>[];
  @override
  Future<void> stopCloudAudio(
    String sessionId, {
    required bool useLocal,
  }) async {
    switches.add((sessionId, useLocal));
  }

  final segments = <TranscriptSegment>[];
  int middleWriteFailures = 0;
  bool failGapWrite = false;
  final previous = <TimelineItem>[];
  @override
  Future<List<TimelineItem>> timeline(String directory) async => [
    ...previous,
    for (final s in segments)
      TimelineItem.fromMap({
        ...s.toMap(),
        'kind': 'transcript',
        'sampleOffset': s.startSample,
      }),
    for (final (start, end) in gaps)
      TimelineItem.fromMap({
        'type': cloudGapEventType,
        'sampleOffset': start,
        'payload': {'fromSample': start, 'toSample': end},
      }),
  ];
  final gaps = <(int, int)>[];
  @override
  Future<void> commitTranscriptSegment(TranscriptSegment segment) async {
    if (segment.startSample == 1600 && middleWriteFailures > 0) {
      middleWriteFailures--;
      throw StateError('Failed to save middle sentence');
    }
    segments.add(segment);
  }

  @override
  Future<void> commitStage1Event(
    String directory, {
    required String type,
    required int sampleOffset,
    Map<String, Object?> payload = const {},
  }) async {
    expect(type, 'bailian_transcription_gap');
    if (failGapWrite) throw StateError('Failed to save gap');
    gaps.add((sampleOffset, payload['toSample'] as int));
  }
}

class _ServerTask {
  _ServerTask(this.socket);
  final WebSocket socket;
  late String id;
  final frames = <List<int>>[];
  bool finished = false;

  void event(String event, [Map payload = const {}]) {
    socket.add(
      jsonEncode({
        'header': {'event': event, 'task_id': id},
        'payload': payload,
      }),
    );
  }

  void sentence(
    String text,
    int begin,
    int end, {
    bool finalSentence = true,
    int? reportedSeconds,
  }) {
    event('result-generated', {
      if (reportedSeconds != null) 'usage': {'duration': reportedSeconds},
      'output': {
        'sentence': {
          'begin_time': begin,
          'end_time': end,
          'text': text,
          'sentence_end': finalSentence,
        },
      },
    });
  }
}

Future<void> until(bool Function() ready) async {
  final timeout = Stopwatch()..start();
  while (!ready()) {
    if (timeout.elapsed > const Duration(seconds: 4)) {
      fail('Timed out waiting for fixture');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

CaptureSnapshot snapshot(String state, int committed, {bool cloud = true}) =>
    CaptureSnapshot.fromMap({
      'sessionId': 'record1',
      'directory': '/record1',
      'state': state,
      'bailianRealtime': cloud,
      'lastCommittedSample': committed,
      'committedMs': committed ~/ 16,
    });

void main() {
  test(
    'Bailian handshake stays at the confirmed address on redirect',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      server.listen((request) async {
        requests.add(request.uri.path);
        request.response.contentLength = 0;
        if (request.uri.path == '/confirmed') {
          request.response.statusCode = HttpStatus.temporaryRedirect;
          request.response.headers.set(HttpHeaders.locationHeader, '/other');
        } else {
          request.response.statusCode = HttpStatus.forbidden;
        }
        await request.response.close();
      });
      final config = BailianConnection(
        Uri.parse('ws://127.0.0.1:${server.port}/confirmed'),
        'synthetic-test-key',
      );
      await expectLater(
        connectBailian(config),
        throwsA(isA<WebSocketException>()),
      );
      expect(requests, ['/confirmed']);
    },
  );

  test(
    'unsaved gap stays visible and persists once the next read succeeds',
    () async {
      final store = _Store()
        ..middleWriteFailures = 3
        ..failGapWrite = true;
      final live = await _recordThreeFinals(store, bailianModel);
      expect(live.saveFailed, isTrue);
      final rows = await live.readTimeline('/record1');
      expect(hasCompleteCloudTranscript(rows), isFalse);
      expect(pendingTranscriptionGaps(rows).single.sampleOffset, 1600);
      expect(store.gaps, isEmpty);
      store.failGapWrite = false;
      await Future.wait([
        live.readTimeline('/record1'),
        live.readTimeline('/record1'),
      ]);
      expect(store.gaps, [(1600, 3200)]);
      expect(live.saveFailed, isFalse);
      expect(
        hasCompleteCloudTranscript(await store.timeline('/record1')),
        isFalse,
      );
    },
  );
  test('a failed gap write alone does not report a lost sentence', () async {
    final store = _Store()..failGapWrite = true;
    final live = BailianRecording(store, BailianSettings());
    addTearDown(live.dispose);
    await live.observe(snapshot('recording', 0));
    await live.observe(
      snapshot('completed', 1600),
      onUnsavedTranscript: () => fail('No transcript was produced'),
    );
    expect(live.saveFailed, isTrue);
    final rows = await live.readTimeline('/record1');
    expect(pendingTranscriptionGaps(rows).single.sampleOffset, 0);
  });

  for (final model in [bailianModel, bailianParaformerModel]) {
    for (final failures in [2, 3]) {
      test(
        '$model stop reconciles middle sentence after $failures failed writes',
        () async {
          final store = _Store()..middleWriteFailures = failures;
          var unsavedNotifications = 0;
          final live = await _recordThreeFinals(
            store,
            model,
            onUnsavedTranscript: () => unsavedNotifications++,
          );
          expect(unsavedNotifications, failures == 2 ? 0 : 1);
          final reopened = await store.timeline('/record1');
          expect(
            reopened.where((r) => r.isTranscript).map((r) => r.text),
            unorderedEquals(
              failures == 2 ? ['first', 'middle', 'last'] : ['first', 'last'],
            ),
          );
          expect(store.gaps, failures == 2 ? isEmpty : [(1600, 3200)]);
          expect(hasCompleteCloudTranscript(reopened), failures == 2);
          expect(live.saveFailed, isFalse);
        },
      );
    }
  }

  for (final (model, language) in [
    (bailianModel, BailianLanguage.auto),
    for (final option in BailianLanguage.values)
      (bailianParaformerModel, option),
  ]) {
    test(
      '$model ${language.name} live handshake, partial/final, offline gap, reconnect clock and pause gate',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final usageDirectory = await Directory.systemTemp.createTemp(
          'moment-usage-recording-',
        );
        addTearDown(() => usageDirectory.delete(recursive: true));
        final tasks = <_ServerTask>[];
        final subscription = server.listen((request) async {
          expect(
            request.headers.value('Authorization'),
            'Bearer synthetic-test-key',
          );
          final task = _ServerTask(await WebSocketTransformer.upgrade(request));
          task.socket.listen((data) {
            if (data is List<int>) {
              task.frames.add(data);
              return;
            }
            final command = jsonDecode(data as String);
            final header = command['header'];
            if (header['action'] == 'run-task') {
              task.id = header['task_id'];
              expect(task.id.length, 32);
              expect(command['payload'], {
                'task_group': 'audio',
                'task': 'asr',
                'function': 'recognition',
                'model': model,
                'parameters': {
                  'format': 'pcm',
                  'sample_rate': 16000,
                  if (language != BailianLanguage.auto)
                    'language_hints': [language.name],
                },
                'input': {},
              });
              tasks.add(task);
            } else {
              expect(header['action'], 'finish-task');
              expect(header['task_id'], task.id);
              task.finished = true;
            }
          });
        });
        final store = _Store();
        final pcm = StreamController<Map>.broadcast(sync: true);
        final target = BailianConnection(
          bailianEndpoint('ws-review.cn-beijing.maas.aliyuncs.com')!,
          'synthetic-test-key',
          modelId: model,
          language: language,
        );
        final settings = BailianSettings()
          ..enabled = model == bailianModel
          ..connection = target;
        final live = BailianRecording(
          store,
          settings,
          pcmEvents: pcm.stream,
          retryDelay: const Duration(milliseconds: 20),
          connect: (config) {
            expect(config.matches(target), isTrue);
            return connectBailian(
              BailianConnection(
                Uri.parse('ws://127.0.0.1:${server.port}/'),
                config.key,
                modelId: config.modelId,
              ),
            );
          },
          saveUsage: (_, attempt) =>
              SpeechUsageStore.save(usageDirectory.path, attempt),
        )..listen();
        void frame(int start, int byte, {String id = 'record1'}) => pcm.add({
          'sessionId': id,
          'startSample': start,
          'pcm': Uint8List.fromList(List.filled(3200, byte)),
        });
        addTearDown(() async {
          live.dispose();
          await pcm.close();
          for (final task in tasks) {
            await task.socket.close();
          }
          await subscription.cancel();
          await server.close(force: true);
        });

        await live.observe(snapshot('recording', 0, cloud: false));
        frame(0, 8);
        expect(tasks, isEmpty);
        await live.observe(
          snapshot('recording', 0),
        ); // Native event can arrive before start returns.
        if (model == bailianParaformerModel) {
          await live.authorizeNewRecording(snapshot('recording', 0));
          expect(live.isAuthorized('record1'), isFalse);
          await live.authorizeNewRecording(
            snapshot('recording', 0),
            confirmedConnection: BailianConnection(target.endpoint, target.key),
          );
          expect(live.isAuthorized('record1'), isFalse);
        }
        await live.authorizeNewRecording(
          snapshot('recording', 0),
          confirmedConnection: target,
        );
        await until(() => tasks.isNotEmpty);
        final first = tasks.first;
        frame(0, 1);
        expect(first.frames, isEmpty);
        first.event('task-started');
        await until(() => first.frames.isNotEmpty);
        frame(1600, 9, id: 'another-record');
        frame(1600, 2);
        await until(() => first.frames.length == 2);
        first.sentence(
          '草稿',
          0,
          100,
          finalSentence: false,
          reportedSeconds: 1000,
        );
        await until(() => live.partial == '草稿');
        final draft = live.liveTimeline('record1', []).single;
        expect(draft.text, '草稿');
        expect(draft.type, 'liveDraft');
        first.sentence('第一句', 0, 100, reportedSeconds: 2);
        first.sentence('第一句', 0, 100, reportedSeconds: 2);
        await until(() => live.partial.isEmpty);
        final finalRow = live.liveTimeline('record1', []).single;
        expect(finalRow.playbackId, draft.playbackId);
        expect(finalRow.text, '第一句');
        expect(live.liveTimeline('record1', [finalRow]), hasLength(1));
        expect(store.segments, isEmpty); // Wait for native disk high-water.
        await live.observe(snapshot('recording', 3200));
        await until(() => store.segments.length == 1);
        // Editing settings later cannot retarget a granted session or its retries.
        settings.connection = BailianConnection(
          Uri.parse(defaultBailianEndpoint),
          'different-fixture',
        );
        await first.socket.close();
        await until(() => live.status == BailianStatus.reconnecting);
        frame(
          3200,
          3,
        ); // Original audio continues; this frame is never replayed.
        await until(() => tasks.length == 2);
        final second = tasks[1];
        second.event('task-started');
        await until(() => live.status == BailianStatus.live);
        frame(4800, 4);
        await until(() => second.frames.length == 1);
        expect(second.frames.single.first, 4);
        live.suspend('record1');
        await until(() => second.finished);
        await live.observe(
          snapshot('recording', 6400),
        ); // In-flight native snapshot.
        frame(6400, 5);
        second.sentence('重连后', 0, 100);
        second.event('task-finished');
        await live.observe(snapshot('paused', 8000));
        expect(second.frames.length, 1);
        await live.observe(snapshot('recording', 8000));
        await until(() => tasks.length == 3);
        final third = tasks[2];
        third.event('task-started');
        await until(() => live.status == BailianStatus.live);
        frame(8000, 6);
        await until(() => third.frames.length == 1);
        final end = live.observe(
          snapshot('completed', 9600),
          onUnsavedTranscript: () => fail('Only a connection gap occurred'),
        );
        await until(() => third.finished);
        third.sentence('继续录音', 0, 100);
        third.event('task-finished', {
          'usage': {'duration': 3},
        });
        await end;
        expect(
          store.segments.map((s) => (s.startSample, s.endSample, s.text)),
          [(0, 1600, '第一句'), (4800, 6400, '重连后'), (8000, 9600, '继续录音')],
        );
        expect(store.segments.map((s) => s.modelId), everyElement(model));
        expect(store.gaps, [(1600, 4800), (6400, 8000)]);
        final receipts = {
          for (final r in await SpeechUsageStore.read(
            usageDirectory.path,
          ).toList())
            r.id: r,
        };
        expect(receipts.keys, unorderedEquals(tasks.map((t) => t.id)));
        final firstUsage = receipts[first.id]!,
            secondUsage = receipts[second.id]!,
            thirdUsage = receipts[third.id]!;
        expect(firstUsage.failure?.reason, SpeechFailureReason.socketClosed);
        expect(firstUsage.failure?.stage, SpeechStage.streaming);
        expect(firstUsage.failure?.at.isUtc, isTrue);
        expect(secondUsage.failure, isNull);
        expect(thirdUsage.failure, isNull);
        // Only the second task was retried. The third follows a user pause.
        expect(
          [
            firstUsage.retryIndex,
            secondUsage.retryIndex,
            thirdUsage.retryIndex,
          ],
          [null, 1, null],
        );
        expect(
          [
            firstUsage.sentSamples,
            secondUsage.sentSamples,
            thirdUsage.sentSamples,
          ],
          [3200, 1600, 1600],
        );
        expect(
          [firstUsage.status, secondUsage.status, thirdUsage.status],
          [
            SpeechAttemptStatus.failed,
            SpeechAttemptStatus.complete,
            SpeechAttemptStatus.complete,
          ],
        );
        expect(
          [
            firstUsage.reportedSeconds,
            secondUsage.reportedSeconds,
            thirdUsage.reportedSeconds,
          ],
          [2, null, 3],
        );
        final raw =
            jsonDecode(
                  await File(
                    '${usageDirectory.path}/speech_usage_v1/${first.id}.json',
                  ).readAsString(),
                )
                as Map;
        expect(
          raw.keys,
          unorderedEquals([
            'startedAt',
            'sentSamples',
            'reportedSeconds',
            'status',
            'failure',
          ]),
        );
        expect(
          (raw['failure'] as Map).keys,
          unorderedEquals(['reason', 'stage', 'at']),
        );
        expect(tasks.map((task) => task.frames.map((f) => f.first).toList()), [
          [1, 2],
          [4],
          [6],
        ]);
      },
    );
  }

  test(
    'a lookup error retries once before an explicit rejection stops retries',
    () async {
      final target = BailianConnection(
        bailianEndpoint('ws-401.cn-beijing.maas.aliyuncs.com')!,
        'synthetic',
      );
      final settings = BailianSettings()
        ..enabled = true
        ..connection = target;
      final usage = <SpeechUsage>[];
      var attempts = 0;
      final live = BailianRecording(
        _Store(),
        settings,
        retryDelay: Duration.zero,
        saveUsage: (_, attempt) async => usage.add(attempt),
        connect: (config) async {
          if (++attempts == 1) {
            throw SocketException(
              "Failed host lookup: '${config.endpoint.host}'",
            );
          }
          throw const WebSocketException('Access denied', 403);
        },
      );
      addTearDown(live.dispose);
      await live.authorizeNewRecording(snapshot('recording', 0));
      await until(() => live.status == BailianStatus.checkSettings);
      await live.observe(snapshot('completed', 0));
      expect(attempts, 2);
      final failed = usage.where((u) => u.status == SpeechAttemptStatus.failed);
      expect(failed.map((u) => u.retryIndex), [null, 1]);
      expect(failed.map((u) => u.failure?.code), [
        null,
        SpeechFailureCode.http403,
      ]);
    },
  );

  test(
    'failed credentials never loop and original range can still be transcribed locally',
    () async {
      final store = _Store();
      final pcm = StreamController<Map>.broadcast(sync: true);
      final settings = BailianSettings()
        ..enabled = true
        ..connection = BailianConnection(
          Uri.parse(defaultBailianEndpoint),
          'synthetic',
        );
      var attempts = 0;
      final usage = <SpeechUsage>[];
      final live = BailianRecording(
        store,
        settings,
        saveUsage: (_, attempt) async => usage.add(attempt),
        pcmEvents: pcm.stream,
        retryDelay: Duration.zero,
        connect: (_) async {
          attempts++;
          throw const WebSocketException('HTTP 401');
        },
      )..listen();
      await live.authorizeNewRecording(snapshot('recording', 0));
      await until(() => live.status == BailianStatus.checkSettings);
      pcm.add({
        'sessionId': 'record1',
        'startSample': 0,
        'pcm': Uint8List(3200),
      });
      await live.observe(snapshot('completed', 1600));
      expect(attempts, 1);
      expect(usage.last.failure?.stage, SpeechStage.connecting);
      expect(usage.last.failure?.code, SpeechFailureCode.http401);
      expect(usage.last.retryIndex, isNull);
      expect(store.gaps, [(0, 1600)]);
      expect(store.segments, isEmpty);
      live.dispose();
      await pcm.close();
    },
  );

  test(
    'reattaching records only the uncovered end of the previous native capture',
    () async {
      final store = _Store();
      store.previous.add(
        TimelineItem.fromMap({
          'kind': 'transcript',
          'sampleOffset': 0,
          'endSample': 3200,
        }),
      );
      final live = BailianRecording(store, BailianSettings());
      await live.observe(snapshot('recording', 4800));
      await live.observe(snapshot('completed', 6400));
      expect(store.gaps, [(3200, 4800), (4800, 6400)]);
      live.dispose();
    },
  );

  test(
    'revocation cancels pending retries and reattaching cannot authorize audio',
    () async {
      final store = _Store();
      final pcm = StreamController<Map>.broadcast(sync: true);
      final settings = BailianSettings()
        ..enabled = true
        ..connection = BailianConnection(
          Uri.parse(defaultBailianEndpoint),
          'synthetic',
        );
      var attempts = 0;
      BailianRecording makeRecorder() => BailianRecording(
        store,
        settings,
        pcmEvents: pcm.stream,
        localModelReady: () => true,
        retryDelay: const Duration(milliseconds: 40),
        connect: (_) async {
          attempts++;
          throw const WebSocketException('offline');
        },
      )..listen();
      final live = makeRecorder();
      final started = snapshot('recording', 0);
      await live.authorizeNewRecording(started);
      await until(() => live.status == BailianStatus.reconnecting);
      await live.stopCloudAudio(started, useLocal: true);
      await live.authorizeNewRecording(
        started,
      ); // A stale start reply must not reopen the socket.
      expect(store.switches, [('record1', true)]);
      await live.observe(snapshot('paused', 0));
      await live.observe(snapshot('recording', 0));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(attempts, 1);
      expect(settings.enabled, isTrue);
      live.dispose();
      final reattached = makeRecorder();
      await reattached.observe(snapshot('recording', 3200));
      await reattached.observe(snapshot('completed', 3200));
      expect(attempts, 1);
      reattached.dispose();
      await pcm.close();
    },
  );

  test(
    'usage keeps readable tasks and never recreates a deleted recording',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'moment-usage-retention-',
      );
      addTearDown(() => root.delete(recursive: true));
      final record = await Directory('${root.path}/recording').create();
      expect(await SpeechUsageStore.read(record.path).toList(), isEmpty);
      final entry = SpeechUsage(
        id: '0123456789abcdef0123456789abcdef',
        startedAt: DateTime.utc(2026),
        sentSamples: 16000,
        reportedSeconds: 0,
        status: SpeechAttemptStatus.complete,
      );
      var prepared = false;
      await expectLater(
        SpeechUsageStore.save(
          record.path,
          entry,
          prepareDirectory: (path) async {
            expect(path, '${record.path}/speech_usage_v1');
            expect(await Directory(path).list().toList(), isEmpty);
            prepared = true;
            throw const FileSystemException('Backup exclusion unavailable');
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(prepared, isTrue);
      expect(await SpeechUsageStore.read(record.path).toList(), isEmpty);
      await SpeechUsageStore.save(record.path, entry);
      final broken = File(
        '${record.path}/speech_usage_v1/ffffffffffffffffffffffffffffffff.json',
      );
      await broken.writeAsString('{');
      var errors = 0;
      final readable = await SpeechUsageStore.read(record.path).handleError((
        Object _,
      ) {
        errors++;
      }).toList();
      expect(readable.single.id, entry.id);
      expect(readable.single.reportedSeconds, 0);
      expect(readable.single.failure, isNull);
      expect(readable.single.retryIndex, isNull);
      expect(errors, 1);
      await record.delete(recursive: true);
      await expectLater(
        SpeechUsageStore.save(record.path, entry),
        throwsA(isA<FileSystemException>()),
      );
      expect(await record.exists(), isFalse);
    },
  );

  test('only official TLS endpoints accept stored keys', () {
    expect(
      bailianEndpoint(
        'https://ws-demo.cn-beijing.maas.aliyuncs.com/compatible-mode/v1',
      )?.scheme,
      'wss',
    );
    expect(
      bailianEndpoint('https://dashscope-intl.aliyuncs.com')?.path,
      '/api-ws/v1/inference',
    );
    for (final value in [
      'https://trial.cn-beijing.maas.aliyuncs.com',
      'https://workspace-.cn-beijing.maas.aliyuncs.com',
      'ws://dashscope.aliyuncs.com',
      'wss://foo.example',
      'https://dashscope.aliyuncs.com.example.org',
      'wss://dashscope.aliyuncs.com:444',
      'https://user@dashscope.aliyuncs.com',
      'https://dashscope.aliyuncs.com?key=test',
    ]) {
      expect(bailianEndpoint(value), isNull);
    }
  });
}

Future<BailianRecording> _recordThreeFinals(
  _Store store,
  String model, {
  void Function()? onUnsavedTranscript,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final pcm = StreamController<Map>.broadcast(sync: true);
  final ready = Completer<_ServerTask>();
  final subscription = server.listen((request) async {
    final task = _ServerTask(await WebSocketTransformer.upgrade(request));
    task.socket.listen((data) {
      if (data is List<int>) {
        task.frames.add(data);
        return;
      }
      final header = jsonDecode(data as String)['header'];
      if (header['action'] == 'run-task') {
        task.id = header['task_id'];
        task.event('task-started');
        ready.complete(task);
      } else {
        task.event('task-finished');
      }
    });
  });
  final settings = BailianSettings()
    ..enabled = true
    ..connection = BailianConnection(
      Uri.parse(defaultBailianEndpoint),
      'synthetic',
      modelId: model,
    );
  final live = BailianRecording(
    store,
    settings,
    pcmEvents: pcm.stream,
    connect: (config) => connectBailian(
      BailianConnection(
        Uri.parse('ws://127.0.0.1:${server.port}/'),
        config.key,
        modelId: config.modelId,
      ),
    ),
  )..listen();
  addTearDown(() async {
    live.dispose();
    await pcm.close();
    if (ready.isCompleted) await (await ready.future).socket.close();
    await subscription.cancel();
    await server.close(force: true);
  });
  await live.authorizeNewRecording(snapshot('recording', 0));
  final task = await ready.future.timeout(const Duration(seconds: 4));
  await until(() => live.status == BailianStatus.live);
  pcm.add({'sessionId': 'record1', 'startSample': 0, 'pcm': Uint8List(9600)});
  await until(() => task.frames.isNotEmpty);
  task.sentence('first', 0, 100);
  task.sentence('middle', 100, 200);
  task.sentence('last', 200, 300);
  await until(() => live.liveTimeline('record1', []).length == 3);
  await live.observe(snapshot('recording', 4800));
  await until(() => live.saveFailed);
  await live.observe(
    snapshot('completed', 4800),
    onUnsavedTranscript: onUnsavedTranscript,
  );
  return live;
}
