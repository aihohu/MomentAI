import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/session/recording_ports.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/transcript_segment.dart';
import 'package:momentai/product/app_coordinator.dart';

import 'support/fake_bailian_socket.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/sessions.dart';

class _PendingStop extends FakeCaptureGateway {
  final result = Completer<CaptureSnapshot>();
  @override
  Future<CaptureSnapshot> stop() {
    stopCount++;
    return result.future;
  }
}

class _TailSocket extends FakeBailianSocket {
  int sent = 0;
  bool rejectTail = false;
  bool rejectFinish = false;
  bool speaking = false;
  bool finished = false;
  @override
  void add(dynamic data) {
    if (data is Uint8List) {
      if (rejectTail) throw const SocketException('test');
      if (finished) throw StateError('audio after finish');
      sent += data.length ~/ 2;
    } else if (jsonDecode(data as String)['header']['action'] ==
        'finish-task') {
      if (rejectFinish) throw const SocketException('finish');
      finished = true;
      if (speaking) {
        event(
          'result-generated',
          sentence: {
            'text': 'last sentence',
            'begin_time': 50,
            'end_time': sent ~/ 16,
            'sentence_end': true,
          },
        );
      }
    }
    super.add(data);
  }
}

class _Store extends Fake implements CloudRecordingPort {
  final gaps = <(int, int)>[];
  final handovers = <bool>[];
  final finals = <TranscriptSegment>[];
  bool rejectFinal = false;

  @override
  Future<void> stopCloudAudio(
    String sessionId, {
    required bool useLocal,
  }) async {
    handovers.add(useLocal);
  }

  @override
  Future<void> commitStage1Event(
    String directory, {
    required String type,
    required int sampleOffset,
    Map<String, Object?> payload = const {},
  }) async {
    if (type != 'bailian_transcription_gap') throw StateError(type);
    gaps.add((sampleOffset, payload['toSample'] as int));
  }

  @override
  Future<void> commitTranscriptSegment(TranscriptSegment segment) async {
    if (rejectFinal) throw const FileSystemException('test');
    finals.add(segment);
  }
}

class _Settings extends BailianSettings {
  bool allow = true;
  @override
  bool get autoFallback => allow;
}

class _Fixture {
  _Fixture({String model = bailianModel}) {
    settings.enabled = true;
    settings.connection = BailianConnection(
      Uri.parse(defaultBailianEndpoint),
      'synthetic',
      modelId: model,
    );
    live =
        BailianRecording(
            store,
            settings,
            pcmEvents: pcm.stream,
            connect: (target) async {
              if (target.modelId != model) throw StateError("Wrong model");
              attempts++;
              if (offline) throw const SocketException('offline');
              if (denied) throw const WebSocketException('HTTP 403');
              final socket = _TailSocket()..start = !stall;
              sockets.add(socket);
              return socket;
            },
          )
          ..attachFallback((id, dir) async {
            starts++;
            return pending?.future ?? available;
          })
          ..listen();
    addTearDown(() async {
      live.dispose();
      await pcm.close();
    });
  }
  final settings = _Settings();
  final store = _Store();
  final pcm = StreamController<Map>.broadcast(sync: true);
  final sockets = <FakeBailianSocket>[];
  bool offline = false, denied = false, stall = false, available = true;
  int attempts = 0, starts = 0;
  Completer<bool>? pending;
  late final BailianRecording live;
  int cursor = 0;
  List<LocalWindow> get windows => live.localWindows('session');
  List<FakeBailianSocket> get tasks =>
      sockets.where((s) => s.id != null).toList();
  CaptureSnapshot snapshot(String state, {bool permanent = false}) =>
      CaptureSnapshot.fromMap({
        'sessionId': 'session',
        'directory': '/session',
        'state': state,
        'bailianRealtime': true,
        'lastCommittedSample': cursor,
        if (permanent) ...{
          'localFromSample': cursor,
          'cloudStoppedAtSample': cursor,
        },
      });
  Future<void> begin(WidgetTester t) async {
    await live.authorizeNewRecording(snapshot('recording'));
    await t.pump();
  }

  void frame(int value, {int samples = 1600}) {
    final chunk = Uint8List(samples * 2)..first = value;
    pcm.add({'sessionId': 'session', 'startSample': cursor, 'pcm': chunk});
    cursor += samples;
  }

  void inFlight(
    int samples,
    int? at, {
    int? offset,
    String id = 'session',
    int? endUs,
    int rate = 48000,
    int? frames,
    int? capacity,
  }) {
    pcm.add({
      'sessionId': id,
      'startSample': offset ?? cursor,
      'pcm': Uint8List(samples * 2)..first = 2,
      'capturedAtUs': at,
      if (endUs != null) ...{
        'captureEndUs': endUs,
        'inputRate': rate,
        'inputFrames': frames ?? samples * 3,
        'outputCapacity': capacity ?? samples + 32,
      },
    });
  }

  Future<void> breakNetwork(WidgetTester t) async {
    offline = true;
    unawaited(tasks.last.close());
    await t.pump();
    await t.pump(const Duration(seconds: 3));
    expect(live.automaticLocal, isTrue);
  }

  Future<void> firstProbe(WidgetTester t) async {
    offline = false;
    final previous = sockets.length;
    for (var i = 0; i < 20 && sockets.length == previous; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(sockets.length, previous + 1);
    expect(sockets.last.id, isNull);
  }

  Future<void> finish(WidgetTester t) async {
    final done = live.observe(snapshot('completed'));
    await t.pump();
    await done;
  }
}

void main() {
  for (final mode in [
    'queued',
    'already there',
    'boundary',
    'after',
    'no proof',
    'stale',
    'impossible',
    'bad format',
    'future callback',
    'wrong size',
    'wrong capacity',
    'exceeds buffer',
    'finish failed',
  ]) {
    testWidgets('1823896 samples with a delayed 1632-sample tap ($mode)', (
      t,
    ) async {
      final f = _Fixture();
      await f.begin(t);
      while (f.cursor < 1822264) {
        f.frame(1, samples: (1822264 - f.cursor).clamp(0, 16000));
      }
      final socket = f.tasks.single as _TailSocket;
      socket.rejectFinish = mode == 'finish failed';
      socket.event(
        'result-generated',
        sentence: {
          'text': 'final',
          'begin_time': 105000,
          'end_time': 109610,
          'sentence_end': true,
        },
      );
      await t.pump();
      final cut = DateTime.now().microsecondsSinceEpoch - 20000;
      f.live.beginStop('session', cut);
      await f.live.observe(
        CaptureSnapshot.fromMap({
          'state': 'finalizing',
          'directory': '/session',
          'sessionId': 'session',
          'bailianRealtime': true,
          'captureStoppedAtUs': cut + 15000,
          'lastCommittedSample': 1822264,
        }),
      );
      final callback = switch (mode) {
        'already there' => cut - 1000,
        'future callback' => cut + 800000,
        _ => cut + 12000,
      };
      f.inFlight(
        1632,
        callback,
        endUs: switch (mode) {
          'boundary' => cut,
          'after' => cut + 1000,
          'no proof' => null,
          'stale' => cut - 1000001,
          'impossible' => callback + 1,
          _ => cut - 3500,
        },
        rate: mode == 'bad format' ? 0 : 48000,
        frames: switch (mode) {
          'wrong size' => 64,
          'exceeds buffer' => 4797,
          _ => 4800,
        },
        capacity: switch (mode) {
          'wrong capacity' => 1664,
          'exceeds buffer' => 1631,
          _ => 1632,
        },
      );
      f.cursor += 1632;
      final done = f.live.observe(f.snapshot('completed'));
      await t.pump(const Duration(milliseconds: 150));
      await t.pump();
      await done;
      final sent = ['queued', 'already there', 'finish failed'].contains(mode);
      expect(f.cursor, 1823896);
      expect(socket.sent, sent ? 1823896 : 1822264);
      expect(f.attempts, 1);
      if (mode == 'finish failed') {
        expect(f.store.gaps, [(109610 * 16, 1823896)]);
      } else {
        expect(f.store.gaps, sent ? isEmpty : [(1822264, 1823896)]);
      }
      expect(f.store.finals.single.endSample, 109610 * 16);
    });
  }

  testWidgets('earlier queued PCM may arrive after the final buffer', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    final cut = DateTime.now().microsecondsSinceEpoch;
    f.live.beginStop('session', cut);
    f.inFlight(1632, cut - 10, offset: 3232);
    f.cursor = 4864;
    final done = f.live.observe(f.snapshot('completed'));
    await t.pump(const Duration(milliseconds: 10));
    f.inFlight(1632, cut - 103000, offset: 1600);
    await t.pump(const Duration(milliseconds: 150));
    await t.pump();
    await done;
    expect(f.store.gaps, isEmpty);
    expect((f.tasks.single as _TailSocket).sent, 4864);
  });

  testWidgets('two cloud tasks cover all 9036500 samples on a clean stop', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    f.live.suspend('session');
    await f.live.observe(f.snapshot('paused'));
    await t.pump();
    await f.live.observe(f.snapshot('recording'));
    await t.pump();
    while (f.cursor < 9034868) {
      f.frame(1, samples: (9034868 - f.cursor).clamp(0, 16000));
    }
    final cut = DateTime.now().microsecondsSinceEpoch;
    f.live.beginStop('session', cut);
    await f.live.observe(f.snapshot('finalizing'));
    f.inFlight(1632, cut - 500);
    f.cursor += 1632;
    await f.finish(t);
    expect(f.tasks.length, 2);
    expect(
      f.tasks.cast<_TailSocket>().fold<int>(0, (n, s) => n + s.sent),
      9036500,
    );
    expect(f.store.gaps, isEmpty);
  });

  testWidgets('the local stop result does not wait for live PCM or the cloud', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    final native = _PendingStop()..current = f.snapshot('recording');
    final app = AppCoordinator(
      captureGateway: native,
      sessionRepository: FakeSessionRepository(),
      systemGateway: FakeProductSystemGateway(),
      bailian: f.live,
    );
    addTearDown(app.dispose);
    await app.initialize();
    final stamp = DateTime.now().microsecondsSinceEpoch - 500;
    final local = app.stopRecording();
    expect(native.stopCount, 1);
    f.cursor += 1632;
    final saved = native.current = f.snapshot('completed');
    final cloud = f.live.observe(saved);
    native.result.complete(saved);
    await t.pump();
    expect((await local).committedSamples, 3232);
    expect((f.tasks.single as _TailSocket).finished, isFalse);
    f.inFlight(1632, stamp, offset: 1600);
    await t.pump();
    await cloud;
    expect(f.tasks.single.audio, [1, 2]);
    expect(f.store.gaps, isEmpty);
  });

  testWidgets('a stale terminal watermark cannot authorize a tail', (t) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    final cut = DateTime.now().microsecondsSinceEpoch;
    f.live.beginStop('session', cut);
    f.inFlight(1632, cut - 500);
    f.cursor += 1632;
    await f.live.observe(f.snapshot('finalizing'));
    f.cursor -= 10;
    await f.finish(t);
    expect(f.tasks.single.audio, [1]);
    expect(f.store.gaps, [(1600, 3232)]);
  });

  for (final ms in [0, 20, 50, 102, 200, 500]) {
    for (final utterance in ['speaking', 'ended', 'silence']) {
      testWidgets('stop commits $ms ms of queued PCM once ($utterance)', (
        t,
      ) async {
        final f = _Fixture();
        await f.begin(t);
        f.frame(1);
        final socket = f.tasks.single as _TailSocket;
        socket.speaking = utterance == 'speaking';
        if (utterance == 'ended') {
          socket.event(
            'result-generated',
            sentence: {
              'text': 'bye',
              'begin_time': 0,
              'end_time': 80,
              'sentence_end': true,
            },
          );
        }
        await t.pump();
        final cut = DateTime.now().microsecondsSinceEpoch;
        f.live.beginStop('session', cut);
        await f.live.observe(f.snapshot('finalizing'));
        expect(socket.finished, isFalse);
        final end = 1600 + ms * 16;
        while (f.cursor < end) {
          final n = (end - f.cursor).clamp(0, 1600);
          f.inFlight(n, cut - 1000 - (end - f.cursor - n) * 1000 ~/ 16);
          f.cursor += n;
        }
        expect(socket.sent, 1600);
        await f.finish(t);
        expect(socket.finished, isTrue);
        expect(socket.sent, end);
        expect(f.attempts, 1);
        expect(f.store.gaps, isEmpty);
        if (utterance == 'silence') {
          expect(f.store.finals, isEmpty);
        } else {
          expect(
            f.store.finals.single.endSample,
            utterance == 'ended' ? 1280 : end,
          );
        }
      });
    }
  }

  for (final samples in [320, 321]) {
    testWidgets(
      'unobserved clean stop tail retains the 320 sample threshold ($samples)',
      (t) async {
        final f = _Fixture();
        await f.begin(t);
        f.frame(1);
        f.live.beginStop('session', DateTime.now().microsecondsSinceEpoch);
        f.cursor += samples;
        final done = f.live.observe(f.snapshot('completed'));
        await t.pump(const Duration(milliseconds: 150));
        await t.pump();
        await done;
        expect(f.tasks.single.audio, [1]);
        expect(f.store.gaps, samples == 320 ? isEmpty : [(1600, 1921)]);
      },
    );
  }

  testWidgets('expired drain cannot send late frames or re-open a connection', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    final cut = DateTime.now().microsecondsSinceEpoch;
    f.live.beginStop('session', cut);
    f.inFlight(1632, cut - 1);
    await t.pump(const Duration(seconds: 3));
    f.cursor += 1632;
    await f.finish(t);
    expect(f.tasks.single.audio, [1]);
    expect(f.attempts, 1);
    expect(f.store.gaps, [(1600, 3232)]);
  });

  for (final entry in ['notification', 'in-app first', 'stale', 'missing']) {
    testWidgets('native stop respects the first known cutoff ($entry)', (
      t,
    ) async {
      final f = _Fixture();
      await f.begin(t);
      f.frame(1);
      final cut = DateTime.now().microsecondsSinceEpoch - 60000;
      if (entry == 'in-app first') f.live.beginStop('session', cut - 20000);
      await f.live.observe(
        CaptureSnapshot.fromMap({
          'sessionId': 'session',
          'directory': '/session',
          'state': 'finalizing',
          'bailianRealtime': true,
          'lastCommittedSample': f.cursor,
          if (entry != 'missing')
            'captureStoppedAtUs': entry == 'stale' ? cut - 2000000 : cut,
        }),
      );
      f.inFlight(1632, cut - 1000);
      f.cursor += 1632;
      final done = f.live.observe(f.snapshot('completed'));
      await t.pump(const Duration(milliseconds: 150));
      await t.pump();
      await done;
      final verified = entry == 'notification';
      expect(f.tasks.single.audio, verified ? [1, 2] : [1]);
      expect(f.store.gaps, verified ? isEmpty : [(1600, 3232)]);
      expect(f.attempts, 1);
    });
  }

  testWidgets('terminal can arrive before already captured 1632 samples', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    final cut = DateTime.now().microsecondsSinceEpoch;
    f.live.beginStop('session', cut);
    f.cursor += 1632;
    final done = f.live.observe(f.snapshot('completed'));
    await t.pump(const Duration(milliseconds: 10));
    f.inFlight(1632, cut - 1, offset: 1600, id: 'other');
    f.inFlight(1632, cut - 1, offset: 1600);
    await t.pump();
    await done;
    expect(f.tasks.single.audio, [1, 2]);
    expect(f.store.gaps, isEmpty);
  });

  for (final issue in [
    'missing',
    'late',
    'no timestamp',
    'stale',
    'hole',
    'revoke',
    'send',
    'socket',
    'service',
    'interruption',
    'channel',
    'overshoot',
    'target',
  ]) {
    testWidgets('stop cannot treat $issue as a clean 102 ms tail', (t) async {
      final f = _Fixture();
      await f.begin(t);
      f.frame(1);
      final s = f.tasks.single as _TailSocket;
      s.event(
        'result-generated',
        sentence: {
          'text': 'bye',
          'begin_time': 0,
          'end_time': 100,
          'sentence_end': true,
        },
      );
      await t.pump();
      final cut = DateTime.now().microsecondsSinceEpoch;
      f.live.beginStop('session', cut);
      if (issue != 'missing') {
        f.inFlight(issue == 'overshoot' ? 1700 : 1632, switch (issue) {
          'late' => cut,
          'no timestamp' => null,
          'stale' => cut - 2000000,
          _ => cut - 1,
        }, offset: issue == 'hole' ? 1616 : 1600);
      }
      f.cursor += 1632;
      switch (issue) {
        case 'revoke':
          await f.live.stopCloudAudio(f.snapshot('recording'), useLocal: false);
        case 'send':
          s.rejectTail = true;
        case 'socket':
          unawaited(s.close());
        case 'service':
          s.event('task-failed');
        case 'channel':
          f.pcm.addError(StateError('test'));
        case 'target':
          f.settings.enabled = false;
        case 'interruption':
          await f.live.observe(f.snapshot('interrupted'));
      }
      await t.pump();
      final done = f.live.observe(
        f.snapshot(
          issue == 'interruption' ? 'completed_with_gaps' : 'completed',
        ),
      );
      await t.pump(const Duration(milliseconds: 150));
      await t.pump();
      await done;
      expect(s.audio, [1]);
      expect(f.store.gaps, [(1600, 3232)]);
      expect(f.attempts, 1);
    });
  }

  testWidgets('matching tail cannot erase a final write failure', (t) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    (f.tasks.single as _TailSocket).speaking = true;
    f.store.rejectFinal = true;
    final cut = DateTime.now().microsecondsSinceEpoch;
    f.live.beginStop('session', cut);
    f.inFlight(1632, cut - 1);
    f.cursor += 1632;
    var failed = false;
    final done = f.live.observe(
      f.snapshot('completed'),
      onUnsavedTranscript: () => failed = true,
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    await done;
    expect(failed, isTrue);
    expect(f.store.finals, isEmpty);
    expect(f.store.gaps, [(800, 3232)]);
  });

  testWidgets('stop failure drops queued packets and restores a fresh route', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    final cut = DateTime.now().microsecondsSinceEpoch;
    f.live.beginStop('session', cut);
    f.inFlight(1632, cut - 1);
    f.cursor += 1632;
    f.live.restoreAfterFailedAction(f.snapshot('recording'));
    await t.pump();
    f.frame(3);
    await f.finish(t);
    expect(f.tasks.map((s) => s.audio), [
      [1],
      [3],
    ]);
    expect(f.store.gaps, [(1600, 3232)]);
  });

  for (final trailingFrame in [false, true]) {
    testWidgets(
      'clean stop ignores a 16 ms capture tail, delivered: $trailingFrame',
      (t) async {
        final f = _Fixture();
        await f.begin(t);
        f.frame(1);
        f.tasks.single.event(
          'result-generated',
          sentence: {
            'text': 'final',
            'begin_time': 0,
            'end_time': 100,
            'sentence_end': true,
          },
        );
        await t.pump();
        f.live.suspend('session');
        if (trailingFrame) {
          f.frame(2, samples: 256);
        } else {
          f.cursor += 256;
        }
        await t.pump();
        await f.finish(t);
        expect(f.tasks.single.audio, [1]);
        expect(f.store.finals.single.endSample, 1600);
        expect(f.store.gaps, isEmpty);
      },
    );
  }
  testWidgets('a real disconnect still records the last 16 ms', (t) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    f.tasks.single.event(
      'result-generated',
      sentence: {
        'text': 'final',
        'begin_time': 0,
        'end_time': 100,
        'sentence_end': true,
      },
    );
    await t.pump();
    f.frame(2, samples: 256);
    unawaited(f.tasks.single.close());
    await t.pump();
    f.live.suspend('session');
    await f.finish(t);
    expect(f.store.gaps, [(1600, 1856)]);
  });
  testWidgets('clean stop preserves a larger native audio backlog', (t) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    f.live.suspend('session');
    f.frame(2, samples: 1600);
    await f.finish(t);
    expect(f.tasks.single.audio, [1]);
    expect(f.store.gaps, [(1600, 3200)]);
  });

  for (final extra in [320, 321]) {
    testWidgets(
      'stop tolerance applies once to the entire $extra sample tail',
      (t) async {
        final f = _Fixture();
        await f.begin(t);
        f.frame(1);
        f.live.suspend('session');
        f.frame(2, samples: 160);
        f.frame(3, samples: extra - 160);
        await f.finish(t);
        expect(f.tasks.single.audio, [1]);
        expect(f.store.gaps, extra == 320 ? isEmpty : [(1600, 1600 + extra)]);
      },
    );
  }

  testWidgets('a pause cannot grant a later task a clean stop', (t) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    f.live.suspend('session');
    f.frame(2, samples: 256);
    await t.pump();
    await f.live.observe(f.snapshot('paused'));
    await f.live.observe(f.snapshot('recording'));
    await t.pump();
    f.frame(3);
    await f.finish(t);
    expect(f.tasks.map((s) => s.audio), [
      [1],
      [3],
    ]);
    expect(f.store.gaps, [(1600, 1856)]);
  });

  testWidgets('stopping from pause keeps the earlier interruption visible', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    f.live.suspend('session');
    f.frame(2, samples: 256);
    await t.pump();
    await f.live.observe(f.snapshot('paused'));
    f.live.suspend('session');
    await f.finish(t);
    expect(f.store.gaps, [(1600, 1856)]);
  });

  testWidgets('no cloud audio means a short recording still has a gap', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.live.suspend('session');
    f.cursor += 256;
    await f.finish(t);
    expect(f.store.gaps, [(0, 256)]);
  });

  testWidgets(
    'reconnecting before takeover never increments the live handover count',
    (t) async {
      final f = _Fixture();
      await f.begin(t);
      for (var i = 0; i < 5; i++) {
        final start = f.cursor;
        f.frame(1);
        unawaited(f.tasks.last.close());
        await t.pump();
        f.frame(2);
        await t.pump(const Duration(seconds: 1));
        expect(f.live.automaticLocal, isFalse);
        expect(f.live.fallbackExtended, isFalse);
        expect(f.windows.last, (start: start, end: f.cursor));
        f.frame(3, samples: 30 * 16000);
        f.tasks.last.event(
          'result-generated',
          sentence: {
            'text': 'ok',
            'begin_time': 0,
            'end_time': 30000,
            'sentence_end': true,
          },
        );
        await t.pump();
      }
      expect(f.starts, 0);
      await f.breakNetwork(t);
      expect(f.live.fallbackExtended, isFalse);
      await f.finish(t);
    },
  );

  testWidgets(
    'a split replacement keeps the full preview and earlier rows until caught up',
    (t) async {
      final f = _Fixture();
      await f.begin(t);
      f.frame(1, samples: 40 * 16000);
      void sentence(int start, int end, String text, bool complete) {
        f.tasks.single.event(
          'result-generated',
          sentence: {
            'begin_time': start * 1000,
            'end_time': end * 1000,
            'text': text,
            'sentence_end': complete,
          },
        );
      }

      sentence(0, 2, 'earlier', true);
      sentence(2, 38, 'one long draft', false);
      await t.pump();
      await f.live.observe(f.snapshot('recording'));
      await f.breakNetwork(t);
      expect(f.windows.single.start, 2 * 16000);
      final first = f.live.liveTimeline('session', []).first;
      final bookmark = TimelineItem.fromMap({
        'kind': 'captureEvent',
        'type': 'bookmark',
        'sampleOffset': 12 * 16000,
      });
      final history = [first, bookmark];
      List<String> visible() => f.live
          .liveTimeline('session', history)
          .map((row) => row.isBookmark ? 'mark' : row.text)
          .toList();
      final preview = ['earlier', 'one long draft', 'mark'];
      expect(visible(), preview);
      TimelineItem finishPart(int start, int end, String text) {
        final segment = TranscriptSegment.fromMap({
          'sessionId': 'session',
          'directory': '/session',
          'segmentId': 'local-$start',
          'text': text,
          'startSample': start * 16000,
          'endSample': end * 16000,
        });
        f.live.localFinal(segment);
        return TimelineItem.fromMap({
          ...segment.toMap(),
          'kind': 'transcript',
          'sampleOffset': start * 16000,
        });
      }

      final part = finishPart(2, 23, 'part one');
      expect(visible(), preview);
      history.insert(1, part);
      expect(visible(), preview);
      final last = finishPart(23, 40, 'part two');
      final expected = ['earlier', 'part one', 'mark', 'part two'];
      expect(visible(), expected);
      history.add(last);
      expect(visible(), expected);
      await f.finish(t);
    },
  );

  for (final model in [bailianModel, bailianParaformerModel]) {
    testWidgets(
      '$model switches on committed sample boundaries without replay',
      (t) async {
        final f = _Fixture(model: model);
        await f.begin(t);
        f.frame(1);
        f.tasks.single.event(
          'result-generated',
          sentence: {
            'text': 'first',
            'begin_time': 0,
            'end_time': 100,
            'sentence_end': true,
          },
        );
        await t.pump();
        await f.live.observe(f.snapshot('recording'));
        f.frame(2);
        await f.live.observe(f.snapshot('recording'));
        await f.breakNetwork(t);
        f.frame(3);
        await f.live.observe(f.snapshot('recording'));
        expect(f.windows.single, (start: 1600, end: null));
        await f.firstProbe(t);
        await t.pump(const Duration(seconds: 29));
        expect(f.live.automaticLocal, isTrue);
        f.frame(4);
        await t.pump(const Duration(seconds: 1));
        expect(f.live.automaticLocal, isFalse);
        expect(f.windows.single, (start: 1600, end: 6400));
        f.frame(5);
        f.tasks.last.event(
          'result-generated',
          sentence: {
            'text': 'last',
            'begin_time': 0,
            'end_time': 100,
            'sentence_end': true,
          },
        );
        await t.pump();
        await f.finish(t);
        expect(f.tasks.map((s) => s.audio), [
          [1, 2],
          [5],
        ]);
        expect(
          f.sockets.where((s) => s.id == null).every((s) => s.audio.isEmpty),
          isTrue,
        );
        expect(f.store.gaps, isEmpty);
        expect(f.store.finals.map((s) => s.startSample), [0, 6400]);
        expect(f.store.handovers, isEmpty);
        expect(f.settings.enabled, isTrue);
      },
    );
  }

  testWidgets(
    'five actual fallbacks extend stability to 300s, failed checks restart the clock',
    (t) async {
      final f = _Fixture();
      await f.begin(t);
      for (var count = 1; count <= 5; count++) {
        f.frame(10);
        await f.breakNetwork(t);
        expect(f.live.fallbackExtended, count >= 5);
        f.frame(20);
        await f.firstProbe(t);
        if (count == 5) {
          await t.pump(const Duration(seconds: 290));
          f.offline = true;
          await t.pump(const Duration(seconds: 10));
          expect(f.live.automaticLocal, isTrue);
          await f.firstProbe(t);
        }
        await t.pump(Duration(seconds: count == 5 ? 299 : 29));
        expect(f.tasks.length, count);
        expect(f.live.automaticLocal, isTrue);
        await t.pump(const Duration(seconds: 1));
        expect(f.live.status, BailianStatus.live);
        expect(f.live.automaticLocal, isFalse);
        expect(f.tasks.length, count + 1);
        expect(f.starts, count);
      }
      expect(f.windows.length, 5);
      f.frame(30, samples: 5 * 60 * 16000);
      expect(f.live.fallbackExtended, isFalse);
      await f.finish(t);
    },
  );

  testWidgets(
    'initial offline service uses local but a brief outage stays on cloud',
    (t) async {
      final f = _Fixture()..offline = true;
      await f.begin(t);
      await t.pump(const Duration(milliseconds: 750));
      f.offline = false;
      await t.pump(const Duration(seconds: 3));
      expect(f.starts, 0);
      expect(f.live.status, BailianStatus.live);
      await f.breakNetwork(t);
      f.frame(1);
      await t.pump(const Duration(minutes: 5));
      expect(f.windows.length, 1);
      expect(f.live.fallbackExtended, isFalse);
      await f.finish(t);
    },
  );

  testWidgets(
    'auth rejection switches immediately without probes or resumed uploads',
    (t) async {
      final f = _Fixture()..denied = true;
      await f.begin(t);
      expect(f.live.automaticLocal, isTrue);
      f.frame(1);
      await f.live.observe(f.snapshot('paused'));
      await f.live.observe(f.snapshot('recording'));
      await t.pump(const Duration(minutes: 10));
      expect(f.attempts, 1);
      expect(f.live.status, BailianStatus.checkSettings);
      await f.finish(t);
      expect(f.store.gaps, isEmpty);
    },
  );

  testWidgets('handshake timeout does not add another grace period', (t) async {
    final f = _Fixture()..stall = true;
    await f.begin(t);
    await t.pump(const Duration(seconds: 8));
    expect(f.live.automaticLocal, isTrue);
    await f.finish(t);
  });

  testWidgets(
    'pause cancels probes and resume needs a fresh stability period',
    (t) async {
      final f = _Fixture()..offline = true;
      await f.begin(t);
      await t.pump(const Duration(seconds: 3));
      await f.firstProbe(t);
      await t.pump(const Duration(seconds: 21));
      await f.live.observe(f.snapshot('paused'));
      final attempts = f.attempts;
      await t.pump(const Duration(minutes: 1));
      expect(f.attempts, attempts);
      await f.live.observe(f.snapshot('recording'));
      await f.firstProbe(t);
      await t.pump(const Duration(seconds: 29));
      expect(f.tasks, isEmpty);
      await t.pump(const Duration(seconds: 1));
      expect(f.tasks.length, 1);
      expect(f.starts, 1);
      await f.finish(t);
    },
  );

  testWidgets(
    'manual stop during fallback keeps local and prevents cloud restart',
    (t) async {
      final f = _Fixture()..offline = true;
      await f.begin(t);
      await t.pump(const Duration(seconds: 3));
      await f.firstProbe(t);
      f.frame(1);
      await f.live.stopCloudAudio(f.snapshot('recording'), useLocal: false);
      expect(f.store.handovers, [true]);
      await f.live.observe(f.snapshot('recording', permanent: true));
      expect(f.windows.single, (start: 0, end: 1600));
      final attempts = f.attempts;
      await t.pump(const Duration(minutes: 10));
      expect(f.attempts, attempts);
      expect(f.live.isAuthorized('session'), isFalse);
      await f.finish(t);
    },
  );

  testWidgets('missing model preserves retry and never announces a handover', (
    t,
  ) async {
    final f = _Fixture()
      ..available = false
      ..offline = true;
    await f.begin(t);
    await t.pump(const Duration(seconds: 4));
    expect(f.live.automaticLocal, isFalse);
    expect(f.live.fallbackUnavailable, isTrue);
    f.offline = false;
    await t.pump(const Duration(seconds: 20));
    expect(f.live.status, BailianStatus.live);
    expect(f.live.fallbackUnavailable, isFalse);
    await f.finish(t);
  });

  testWidgets('failed task start keeps the local interval open until ready', (
    t,
  ) async {
    final f = _Fixture()..offline = true;
    await f.begin(t);
    await t.pump(const Duration(seconds: 3));
    f.stall = true;
    await f.firstProbe(t);
    await t.pump(const Duration(seconds: 30));
    f.frame(1);
    expect(f.live.automaticLocal, isTrue);
    expect(f.tasks.single.audio, isEmpty);
    f.tasks.single.event('task-failed', code: 'Throttling');
    await t.pump();
    f.frame(2);
    await f.firstProbe(t);
    await t.pump(const Duration(seconds: 30));
    expect(f.tasks.length, 2);
    expect(f.live.automaticLocal, isTrue);
    f.frame(3);
    f.tasks.last.event('task-started');
    await t.pump();
    f.frame(4);
    expect(f.windows.single, (start: 0, end: 4800));
    expect(f.starts, 1);
    expect(f.tasks.last.audio, [4]);
    await f.finish(t);
    expect(f.store.gaps, isEmpty);
  });

  testWidgets('changed target cannot restart a previously authorized stream', (
    t,
  ) async {
    final f = _Fixture()..offline = true;
    await f.begin(t);
    await t.pump(const Duration(seconds: 3));
    await f.firstProbe(t);
    final attempts = f.attempts;
    f.settings.connection = null;
    await t.pump(const Duration(minutes: 6));
    expect(f.live.automaticLocal, isTrue);
    expect(f.attempts, attempts);
    f.frame(1);
    expect(f.tasks, isEmpty);
    await f.finish(t);
  });

  testWidgets('rejected probe stops checking and keeps the local recognizer', (
    t,
  ) async {
    final f = _Fixture()..offline = true;
    await f.begin(t);
    await t.pump(const Duration(seconds: 3));
    await f.firstProbe(t);
    f.denied = true;
    await t.pump(const Duration(seconds: 10));
    final attempts = f.attempts;
    expect(f.live.status, BailianStatus.checkSettings);
    f.denied = false;
    await t.pump(const Duration(minutes: 6));
    expect(f.live.automaticLocal, isTrue);
    expect(f.attempts, attempts);
    expect(f.starts, 1);
    await f.finish(t);
  });

  testWidgets('an uncommitted handover never writes a zero length gap', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1);
    await f.breakNetwork(t);
    expect(f.windows.single, (start: 0, end: null));
    f.frame(2);
    await f.finish(t);
    expect(f.store.gaps, isEmpty);
  });

  testWidgets('long unfinished speech bounds catch-up to the last minute', (
    t,
  ) async {
    final f = _Fixture();
    await f.begin(t);
    f.frame(1, samples: 65 * 16000);
    await f.live.observe(f.snapshot('recording'));
    await f.breakNetwork(t);
    expect(f.windows.single, (start: 5 * 16000, end: null));
    await f.finish(t);
    expect(f.store.gaps, [(0, 5 * 16000)]);
  });

  testWidgets('outstanding worker cannot switch after recording ends', (
    t,
  ) async {
    final f = _Fixture()
      ..pending = Completer<bool>()
      ..denied = true;
    await f.begin(t);
    expect(f.starts, 1);
    await f.finish(t);
    f.pending!.complete(true);
    await t.pump(const Duration(seconds: 10));
    expect(f.live.automaticLocal, isFalse);
    expect(f.attempts, 1);
  });

  testWidgets('disabled option preserves existing re-connect behavior', (
    t,
  ) async {
    final f = _Fixture()..offline = true;
    f.settings.allow = false;
    await f.begin(t);
    await t.pump(const Duration(minutes: 2));
    expect(f.starts, 0);
    expect(f.attempts, greaterThan(2));
    await f.finish(t);
  });

  testWidgets('temporary cloud choice for a missing model stays cloud only', (
    t,
  ) async {
    final f = _Fixture()..offline = true;
    f.settings.enabled = false;
    final account = f.settings.accounts.single;
    await f.live.authorizeNewRecording(
      f.snapshot('recording'),
      confirmedConnection: account.target(
        account.models.single,
        temporary: true,
      ),
    );
    await t.pump(const Duration(minutes: 1));
    expect(f.attempts, greaterThan(2));
    expect(f.starts, 0);
    expect(f.settings.enabled, isFalse);
    await f.finish(t);
  });
}
