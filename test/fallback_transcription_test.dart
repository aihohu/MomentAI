import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/core/asr/stage1_transcription_controller.dart';
import 'package:momentai/core/asr/transcription_provider.dart';
import 'package:momentai/core/session/recording_ports.dart';
import 'package:momentai/domain/audio/committed_audio_chunk.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/timeline/transcription_gap.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/domain/transcript/transcript_segment.dart';

import 'support/fake_bailian_socket.dart';

class _Cloud extends Fake implements BailianRecording {
  late PrepareLocal prepare;
  List<LocalWindow> windows = [];
  bool authorized = true;
  int failures = 0;

  @override
  void listen() {}
  @override
  void dispose() {}
  @override
  bool isAuthorized(String sessionId) => authorized;
  @override
  BailianStatus get status => BailianStatus.reconnecting;
  @override
  bool get automaticLocal => windows.isNotEmpty && windows.last.end == null;
  @override
  void attachFallback(PrepareLocal prepare) => this.prepare = prepare;
  @override
  void localFailed(String sessionId) => failures++;
  @override
  void localFinal(TranscriptSegment segment) {}
  @override
  void localDrained(String id, int end) {}
  @override
  List<LocalWindow> localWindows(String sessionId) =>
      List.unmodifiable(windows);
  @override
  Future<void> observe(
    CaptureSnapshot snapshot, {
    void Function()? onUnsavedTranscript,
  }) async {
    if (!snapshot.isActiveCapture) authorized = false;
  }

  @override
  Future<List<TimelineItem>> readTimeline(String directory) async => [];
}

class _Store extends Fake implements TranscriptionRuntime, CloudRecordingPort {
  final queue = StreamController<CaptureSnapshot>.broadcast(sync: true);
  final gaps = <GapRange>[];
  final saved = <TranscriptSegment>[];
  final audio = <CommittedAudioChunk>[];
  int highWater = 0;
  bool failWrite = false;

  @override
  Stream<CaptureSnapshot> get events => queue.stream;
  @override
  Future<List<TimelineItem>> timeline(String directory) async => [];
  @override
  Future<List<CommittedAudioChunk>> committedChunks(
    String directory, {
    int afterSample = 0,
  }) async => audio.where((c) => c.endSample > afterSample).toList();
  @override
  Future<void> commitTranscriptSegment(TranscriptSegment segment) async {
    if (failWrite) throw StateError('disk');
    saved.add(segment);
  }

  @override
  Future<void> commitStage1Event(
    String directory, {
    required String type,
    required int sampleOffset,
    Map<String, Object?> payload = const {},
  }) async {
    if (type == cloudGapEventType) {
      gaps.add((start: sampleOffset, end: payload['toSample']! as int));
    }
  }

  void emit({
    String id = 'a',
    int? index,
    String state = 'recording',
    int? manual,
  }) {
    final chunk = index == null
        ? null
        : CommittedAudioChunk(
            sessionId: id,
            directory: id,
            index: index,
            path: '$id/$index.pcm',
            startSample: index * 16000,
            endSample: (index + 1) * 16000,
            sampleRate: 16000,
          );
    if (chunk != null && chunk.endSample > highWater) {
      highWater = chunk.endSample;
      audio.add(chunk);
    }
    queue.add(
      CaptureSnapshot.fromMap({
        'state': state,
        'directory': id,
        'sessionId': id,
        'bailianRealtime': true,
        'lastCommittedSample': highWater,
        'committedMs': highWater ~/ 16,
        if (chunk != null) 'chunk': chunk.toMessage(),
        if (manual != null) ...{
          'cloudStoppedAtSample': manual,
          'localFromSample': manual,
        },
      }),
    );
  }
}

class _Worker extends Fake implements TranscriptionProvider {
  final drafts = StreamController<TranscriptPartial>.broadcast();
  final results = StreamController<TranscriptSegment>.broadcast();
  final statuses = StreamController<TranscriptionWorkerState>.broadcast();
  final feeds = <List<CommittedAudioChunk>>[];
  int ends = 0;
  bool missing = false;
  bool failEnd = false;
  int? reject;
  int? overflow;
  Completer<void>? opening;
  final replay = <CommittedAudioChunk>[];
  @override
  Stream<TranscriptPartial> get partials => drafts.stream;
  @override
  Stream<TranscriptSegment> get segments => results.stream;
  @override
  Stream<TranscriptionWorkerState> get states => statuses.stream;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> startSession(TranscriptionSessionContext context) async {
    await opening?.future;
    if (missing) throw StateError('missing');
    feeds.add([]);
    statuses.add(
      const TranscriptionWorkerState(
        status: TranscriptionWorkerStatus.transcribing,
      ),
    );
  }

  @override
  EnqueueResult tryEnqueue(CommittedAudioChunk chunk) {
    if (chunk.index == reject) return EnqueueResult.workerUnavailable;
    if (chunk.index == overflow) {
      statuses.add(
        const TranscriptionWorkerState(
          status: TranscriptionWorkerStatus.catchUpRequired,
          pendingChunks: 4,
        ),
      );
      return EnqueueResult.queueFull;
    }
    feeds.last.add(chunk);
    return EnqueueResult.accepted;
  }

  @override
  Future<void> transcribeCommittedChunks(
    List<CommittedAudioChunk> chunks,
  ) async {
    replay.addAll(chunks);
    feeds.last.addAll(chunks);
  }

  @override
  Future<void> endSession() async {
    ends++;
    if (failEnd) throw StateError('lost worker');
    if (feeds.isEmpty || feeds.last.isEmpty) return;
    final first = feeds.last.first;
    results.add(
      TranscriptSegment(
        segmentId: '${first.sessionId}-${first.startSample}',
        sessionId: first.sessionId,
        directory: first.directory,
        startSample: first.startSample,
        endSample: feeds.last.last.endSample,
        text: 'sample',
        rawText: 'sample',
        language: 'en',
        source: 'sherpa_onnx',
        modelId: 'test',
        isFinal: true,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    await results.close();
    await drafts.close();
    await statuses.close();
  }
}

class _Refinement extends Fake implements FullTextRefinementService {
  final requests = <FullTextRefinementRequest>[];
  @override
  Future<RefinedFullTextDocument> refine(
    FullTextRefinementRequest request,
  ) async {
    requests.add(request);
    return RefinedFullTextDocument.fromMap({'sessionId': request.sessionId});
  }
}

void main() {
  group('automatic local windows', _windowTests);
  group('Bailian and the transcription runtime', _runtimeTests);
}

void _windowTests() {
  late _Store store;
  late _Cloud cloud;
  late _Worker worker;
  late _Refinement refinement;
  late Stage1TranscriptionController controller;
  setUp(() async {
    cloud = _Cloud();
    store = _Store();
    worker = _Worker();
    refinement = _Refinement();
    controller = Stage1TranscriptionController(
      bridge: store,
      provider: worker,
      bailian: cloud,
      fullTextRefinementService: refinement,
    );
    await controller.initialize();
    store.emit();
    await controller.drainRuntimeEvents();
  });
  tearDown(() async {
    controller.dispose();
    await store.queue.close();
  });
  Future<void> prepare() async => expect(await cloud.prepare('a', 'a'), isTrue);
  Future<void> finish({int? manual}) async {
    store.emit(state: 'completed', manual: manual);
    cloud.windows.clear();
    await controller.drainRuntimeEvents();
    await controller.drainRefinements();
    expect(controller.activeSessionId, isNull);
  }

  test(
    'two switches in a chunk isolate recognizers and keep file offsets',
    () async {
      await prepare();
      cloud.windows = [(start: 1500, end: 5000), (start: 9000, end: null)];
      store.emit(index: 0);
      store.emit(index: 0);
      cloud.windows.last = (start: 9000, end: 22100);
      store.emit(index: 1);
      store.emit(index: 2);
      await finish();
      expect(
        worker.feeds.map(
          (w) => w.map((c) => (c.fileStartSample, c.startSample, c.endSample)),
        ),
        [
          [(0, 1500, 5000)],
          [(0, 9000, 16000), (16000, 16000, 22100)],
        ],
      );
      expect(worker.ends, 2);
      expect(store.saved.map((s) => (s.startSample, s.endSample)), [
        (1500, 5000),
        (9000, 22100),
      ]);
      expect(refinement.requests, isEmpty);
      expect(store.gaps, isEmpty);
    },
  );
  test(
    'cancelled preparation cannot run on another recording or on pause',
    () async {
      expect(await cloud.prepare('b', 'a'), isFalse);
      expect(await cloud.prepare('a', 'b'), isFalse);
      final opening = worker.opening = Completer<void>();
      final step = cloud.prepare('a', 'a');
      await Future<void>.delayed(Duration.zero);
      cloud.authorized = false;
      store.emit(state: 'paused');
      opening.complete();
      expect(await step, isFalse);
      await finish();
      expect(worker.ends, 1);
      expect(worker.feeds.single, isEmpty);
      expect(store.gaps, isEmpty);
      expect(await cloud.prepare('a', 'a'), isFalse);
    },
  );
  test('missing model cannot signal an active switch', () async {
    worker.missing = true;
    expect(await cloud.prepare('a', 'a'), isFalse);
    store.emit(index: 0);
    await finish();
    expect(store.saved, isEmpty);
  });
  test('bounded backpressure never decodes the cloud suffix', () async {
    worker.overflow = 1;
    await prepare();
    cloud.windows = [(start: 8500, end: null)];
    store.emit(index: 0);
    cloud.windows[0] = (start: 8500, end: 17500);
    store.emit(index: 1);
    store.emit(index: 2);
    await finish();
    expect(worker.replay.map((c) => (c.startSample, c.endSample)), [
      (16000, 17500),
    ]);
    expect(store.saved.single.endSample, 17500);
    expect(store.gaps, isEmpty);
  });
  test('an unavailable worker only gaps the uncovered local window', () async {
    worker.reject = 1;
    await prepare();
    cloud.windows = [(start: 8500, end: null)];
    store.emit(index: 0);
    cloud.windows[0] = (start: 8500, end: 19800);
    store.emit(index: 1);
    store.emit(index: 2);
    await finish();
    expect(store.gaps, [(start: 16000, end: 19800)]);
    expect(worker.replay, isEmpty);
    expect(cloud.failures, 1);
  });
  test(
    'failed drain marks an unconfirmed tail and suppresses stale output',
    () async {
      worker.failEnd = true;
      await prepare();
      cloud.windows = [(start: 1500, end: 5000)];
      store.emit(index: 0);
      await finish();
      expect(store.gaps, [(start: 1500, end: 5000)]);
      expect(store.saved, isEmpty);
    },
  );
  test(
    'a failed local write cannot be covered by the following cloud segment',
    () async {
      store.failWrite = true;
      await prepare();
      cloud.windows = [(start: 2200, end: 5000)];
      store.emit(index: 0);
      store.emit(index: 1);
      await finish();
      expect(controller.hasIncompleteTranscript('a'), isTrue);
      expect(store.gaps, [(start: 2200, end: 5000)]);
    },
  );
  test('the last automatic local tail alone can be refined', () async {
    await prepare();
    cloud.windows = [(start: 1200, end: 5000)];
    store.emit(index: 0);
    await controller.drainRuntimeEvents();
    await prepare();
    cloud.windows.add((start: 18000, end: null));
    store.emit(index: 1);
    store.emit(state: 'paused');
    store.emit(index: 2);
    cloud.windows[1] = (start: 18000, end: 48000);
    await finish();
    expect(refinement.requests.single.localFromSample, 18000);
    expect(worker.feeds.length, 2);
    expect(store.saved.map((s) => s.startSample), [1200, 18000]);
  });
  test(
    'a manual override inside an open chunk preserves both local ranges',
    () async {
      await prepare();
      cloud.windows = [(start: 9000, end: null)];
      store.emit(index: 0);
      cloud.windows[0] = (start: 9000, end: 18000);
      cloud.authorized = false;
      store.emit(manual: 18000);
      store.emit(index: 1, manual: 18000);
      await finish(manual: 18000);
      final samples = worker.feeds
          .expand((v) => v)
          .fold<int>(0, (n, c) => n + c.sampleCount);
      expect(samples, 32000 - 9000);
      expect(worker.feeds, hasLength(1));
      expect(refinement.requests.single.localFromSample, 9000);
      expect(store.gaps, isEmpty);
    },
  );

  test(
    'a manual switch after a cloud suffix starts a new stream immediately',
    () async {
      await prepare();
      cloud.windows = [(start: 8000, end: 12000)];
      store.emit(index: 0);
      await controller.drainRuntimeEvents();
      cloud.authorized = false;
      store.emit(manual: 18500);
      await controller.drainRuntimeEvents();
      expect(controller.isLocalWorkerActive('a'), isTrue);
      store.emit(index: 1, manual: 18500);
      await finish(manual: 18500);
      expect(
        worker.feeds.map((c) => (c.single.startSample, c.single.endSample)),
        [(8000, 12000), (18500, 32000)],
      );
      expect(refinement.requests.single.localFromSample, 18500);
    },
  );
  test('an empty takeover releases the stream without refinement', () async {
    await prepare();
    store.emit(index: 0);
    cloud.windows = [(start: 16000, end: 16000)];
    await finish();
    expect(worker.ends, 1);
    expect(worker.feeds.single, isEmpty);
    expect(refinement.requests, isEmpty);
    expect(store.gaps, isEmpty);
  });
  test(
    'a long takeover keeps one stream across pause and cloud probes',
    () async {
      await prepare();
      cloud.windows = [(start: 4500, end: null)];
      for (var i = 0; i < 301; i++) {
        store.emit(index: i);
        if (i == 77) store.emit(state: 'paused');
      }
      cloud.windows[0] = (start: 4500, end: 301 * 16000 + 300);
      store.emit(index: 301);
      store.emit(index: 302);
      await finish();
      expect(worker.feeds.single.length, 302);
      expect(worker.feeds.single.last.sampleCount, 300);
      expect(worker.ends, 1);
      expect(store.gaps, isEmpty);
      expect(refinement.requests, isEmpty);
    },
  );
  test(
    'lost event rereads only the missing intersection, never cloud',
    () async {
      await prepare();
      cloud.windows = [(start: 11500, end: 19700)];
      store.audio.add(
        const CommittedAudioChunk(
          sessionId: 'a',
          directory: 'a',
          index: 0,
          path: 'a/0.pcm',
          startSample: 0,
          endSample: 16000,
          sampleRate: 16000,
        ),
      );
      store.emit(index: 1);
      await finish();
      expect(worker.feeds.single.map((c) => (c.startSample, c.endSample)), [
        (11500, 16000),
        (16000, 19700),
      ]);
      expect(store.gaps, isEmpty);
    },
  );
  test(
    'worker exit in a stream never replays the following cloud audio',
    () async {
      await prepare();
      cloud.windows = [(start: 3000, end: null)];
      store.emit(index: 0);
      await controller.drainRuntimeEvents();
      worker.statuses.add(
        const TranscriptionWorkerState(
          status: TranscriptionWorkerStatus.catchUpRequired,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      cloud.windows[0] = (start: 3000, end: 19400);
      store.emit(index: 1);
      store.emit(index: 2);
      await finish();
      expect(worker.feeds.single.single.endSample, 16000);
      expect(cloud.failures, 1);
      expect(store.gaps, [(start: 16000, end: 19400)]);
    },
  );
}

void _runtimeTests() {
  late _Store store;
  late _Worker worker;
  late BailianRecording online;
  late Stage1TranscriptionController controller;
  late StreamController<Map> pcm;
  late List<FakeBailianSocket> sockets;
  late bool offline, available, denied;
  Future<void> setup() async {
    store = _Store();
    worker = _Worker();
    sockets = [];
    available = true;
    denied = offline = false;
    pcm = StreamController<Map>.broadcast(sync: true);
    final settings = BailianSettings()
      ..enabled = true
      ..connection = BailianConnection(
        Uri.parse(defaultBailianEndpoint),
        'synthetic',
      );
    online = BailianRecording(
      store,
      settings,
      localWorkerActive: (id) => controller.isLocalWorkerActive(id),
      pcmEvents: pcm.stream,
      connect: (_) async {
        if (offline) throw const SocketException('offline');
        if (denied) throw const WebSocketException('HTTP 403');
        final socket = FakeBailianSocket();
        sockets.add(socket);
        return socket;
      },
    );
    controller = Stage1TranscriptionController(
      bridge: store,
      provider: worker,
      bailian: online,
      shouldWarmUpRealtime: () async => available,
    );
    await controller.initialize();
  }

  tearDown(() {
    controller.dispose();
    unawaited(store.queue.close());
    unawaited(pcm.close());
  });
  Future<void> authorize(WidgetTester t) async {
    await online.authorizeNewRecording(
      CaptureSnapshot.fromMap({
        'sessionId': 'a',
        'directory': 'a',
        'state': 'recording',
        'bailianRealtime': true,
      }),
    );
    await t.pump();
  }

  Future<void> finish(WidgetTester t) async {
    store.emit(state: 'completed');
    await t.pump();
    // Drain asynchronous segment events, including the zero-duration
    // commit barrier issued by the recognizer when it ends.
    await t.pump(const Duration(milliseconds: 1));
    await controller.drainRuntimeEvents();
    expect(controller.activeSessionId, isNull);
  }

  for (final delay in [1, 3]) {
    testWidgets(
      'reconnect at ${delay}s repairs only the pending suffix without a takeover',
      (t) async {
        await setup();
        store.emit();
        await authorize(t);
        void emit(int index) {
          pcm.add({
            'sessionId': 'a',
            'startSample': index * 16000,
            'pcm': Uint8List(32000)..first = index + 1,
          });
          store.emit(index: index);
        }

        emit(0);
        sockets.single.event(
          'result-generated',
          sentence: {
            'text': 'confirmed',
            'begin_time': 0,
            'end_time': 700,
            'sentence_end': true,
          },
        );
        await t.pump();
        if (delay == 3) worker.opening = Completer<void>();
        offline = delay == 3;
        unawaited(sockets.single.close());
        await t.pump();
        for (var i = 1; i <= delay; i++) {
          emit(i);
          if (i == delay) offline = false;
          await t.pump(const Duration(seconds: 1));
        }
        expect(online.status, BailianStatus.live);
        expect(online.automaticLocal, isFalse);
        worker.opening?.complete();
        emit(delay + 1);
        sockets.last.event(
          'result-generated',
          sentence: {
            'text': 'new',
            'begin_time': 0,
            'end_time': 1000,
            'sentence_end': true,
          },
        );
        await t.pump();
        // Android can publish the same terminal state again while the
        // first end event is still waiting for the cloud task to drain.
        if (delay == 1) store.emit(state: 'completed');
        await finish(t);
        final end = (delay + 1) * 16000;
        expect(sockets.expand((s) => s.audio), [1, delay + 2]);
        final ordered = store.saved
          ..sort((a, b) => a.startSample.compareTo(b.startSample));
        expect(ordered.map((s) => (s.source, s.startSample, s.endSample)), [
          ('bailian', 0, 11200),
          ('sherpa_onnx', 11200, end),
          ('bailian', end, end + 16000),
        ]);
        expect(store.gaps, isEmpty);
      },
    );
  }

  testWidgets('brief loss with no selected model retains an actionable gap', (
    t,
  ) async {
    await setup();
    store.emit();
    await authorize(t);
    available = false;
    pcm.add({'sessionId': 'a', 'startSample': 0, 'pcm': Uint8List(16000)});
    unawaited(sockets.first.close());
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    pcm.add({'sessionId': 'a', 'startSample': 8000, 'pcm': Uint8List(16000)});
    store.emit(index: 0);
    await finish(t);
    expect(worker.feeds, isEmpty);
    expect(store.gaps, [(start: 0, end: 8000)]);
  });

  testWidgets('startup failure before the first chunk can take over', (
    t,
  ) async {
    await setup();
    denied = true;
    await authorize(t);
    expect(online.automaticLocal, isTrue);
    store.emit(index: 0);
    await finish(t);
    expect(worker.feeds.single.single.sampleCount, 16000);
    expect(store.saved.single.source, 'sherpa_onnx');
    expect(store.gaps, isEmpty);
  });
  testWidgets('missing selected model does not start a cached worker', (
    t,
  ) async {
    await setup();
    denied = true;
    available = false;
    await authorize(t);
    expect(online.automaticLocal, isFalse);
    expect(online.fallbackUnavailable, isTrue);
    store.emit(index: 0);
    await finish(t);
    expect(worker.feeds, isEmpty);
    expect(store.gaps, [(start: 0, end: 16000)]);
  });
  testWidgets('local draft follows only its own interval without being saved', (
    t,
  ) async {
    await setup();
    offline = true;
    await authorize(t);
    await t.pump(const Duration(seconds: 3));
    store.emit(index: 0);
    await t.pump();
    void emitDraft(String id, int end) => worker.drafts.add(
      TranscriptPartial(
        sessionId: id,
        startSample: 0,
        endSample: end,
        text: 'in progress',
      ),
    );
    emitDraft('other', 8000);
    emitDraft('a', 32000);
    await t.pump();
    expect(online.partial, isEmpty);
    emitDraft('a', 8000);
    await t.pump();
    expect(online.partial, 'in progress');
    expect(online.liveTimeline('a', []).single.type, 'liveDraft');
    expect(store.saved, isEmpty);
    offline = false;
    await t.pump(const Duration(seconds: 50));
    expect(online.status, BailianStatus.live);
    expect(online.partial, isEmpty);
    emitDraft('a', 16000);
    await t.pump();
    expect(online.liveTimeline('a', []).single.text, 'in progress');
    await finish(t);
    expect(store.saved.single.text, 'sample');
  });

  testWidgets(
    'a long interrupted sentence is recovered locally without reupload or blank frames',
    (t) async {
      await setup();
      store.emit();
      await authorize(t);
      void emit(int index) {
        pcm.add({
          'sessionId': 'a',
          'startSample': index * 16000,
          'pcm': Uint8List(32000)..first = index + 1,
        });
        store.emit(index: index);
      }

      for (var i = 0; i < 37; i++) {
        emit(i);
      }
      sockets.first.event(
        'result-generated',
        sentence: {
          'text': 'a long cloud draft',
          'begin_time': 0,
          'end_time': 36600,
          'sentence_end': false,
        },
      );
      await t.pump();
      List<String> visible() =>
          online.liveTimeline('a', []).map((row) => row.text).toList();
      expect(visible(), ['a long cloud draft']);
      offline = true;
      unawaited(sockets.first.close());
      await t.pump();
      expect(visible(), ['a long cloud draft']);
      for (var i = 37; i < 40; i++) {
        emit(i);
        await t.pump(const Duration(seconds: 1));
      }
      expect(online.automaticLocal, isTrue);
      expect(visible(), ['a long cloud draft']);
      emit(40);
      await t.pump();
      expect(worker.feeds.single.first.startSample, 0);
      expect(worker.feeds.single.length, 41);
      expect(worker.replay, isNotEmpty);
      expect(store.gaps, isEmpty);
      void partial(int end, String text) => worker.drafts.add(
        TranscriptPartial(
          sessionId: 'a',
          startSample: 0,
          endSample: end,
          text: text,
        ),
      );
      partial(16000, 'too short');
      worker.statuses.add(
        const TranscriptionWorkerState(
          status: TranscriptionWorkerStatus.transcribing,
          lastTranscribedSample: 40 * 16000,
        ),
      );
      await t.pump();
      expect(visible(), ['a long cloud draft']);
      partial(40 * 16000, 'local replacement');
      await t.pump();
      expect(visible(), ['local replacement']);
      offline = false;
      await t.pump(const Duration(seconds: 50));
      expect(online.status, BailianStatus.live);
      expect(visible(), ['local replacement']);
      emit(41);
      await t.pump(const Duration(milliseconds: 10));
      expect(visible(), ['sample']);
      expect(store.saved.single.endSample, 41 * 16000);
      expect(sockets.last.audio, [42]);
      await finish(t);
      expect(store.gaps, isEmpty);
    },
  );

  testWidgets(
    'local takes the unfinished sentence and the outage from committed files',
    (t) async {
      await setup();
      store.emit();
      await authorize(t);
      void emit(int index) {
        pcm.add({
          'sessionId': 'a',
          'startSample': index * 16000,
          'pcm': Uint8List(32000)..first = index + 1,
        });
        store.emit(index: index);
      }

      emit(0);
      sockets.single.event(
        'result-generated',
        sentence: {
          'text': 'confirmed',
          'begin_time': 0,
          'end_time': 700,
          'sentence_end': true,
        },
      );
      await t.pump();
      offline = true;
      unawaited(sockets.single.close());
      await t.pump();
      for (var i = 1; i <= 4; i++) {
        emit(i);
        await t.pump(const Duration(seconds: 1));
      }
      expect(online.automaticLocal, isTrue);
      expect(worker.feeds.single.first.startSample, 11200);
      expect(worker.feeds.single.last.endSample, 80000);
      await finish(t);
      expect(store.saved.map((s) => (s.startSample, s.endSample)), [
        (0, 11200),
        (11200, 80000),
      ]);
      expect(sockets.expand((s) => s.audio), [1]);
      expect(store.gaps, isEmpty);
    },
  );

  testWidgets(
    'cloud-local-cloud in one committed chunk writes each span once',
    (t) async {
      void frame(int start, int length, int tag) => pcm.add({
        'sessionId': 'a',
        'startSample': start,
        'pcm': Uint8List(length * 2)..first = tag,
      });
      void finalText(int ms) => sockets.last.event(
        'result-generated',
        sentence: {
          'text': 'test',
          'begin_time': 0,
          'end_time': ms,
          'sentence_end': true,
        },
      );
      await setup();
      store.emit();
      await authorize(t);
      frame(0, 8000, 1);
      finalText(500);
      await t.pump();
      offline = true;
      unawaited(sockets.last.close());
      await t.pump();
      await t.pump(const Duration(seconds: 3));
      expect(online.automaticLocal, isTrue);
      frame(8000, 4000, 2);
      offline = false;
      await t.pump(const Duration(seconds: 40));
      expect(online.automaticLocal, isFalse);
      frame(12000, 4000, 3);
      finalText(250);
      await t.pump();
      store.emit(index: 0);
      await finish(t);
      final ordered = store.saved
        ..sort((a, b) => a.startSample.compareTo(b.startSample));
      expect(ordered.map((s) => (s.source, s.startSample, s.endSample)), [
        ('bailian', 0, 8000),
        ('sherpa_onnx', 8000, 12000),
        ('bailian', 12000, 16000),
      ]);
      expect(sockets.expand((s) => s.audio), [1, 3]);
      expect(store.gaps, isEmpty);
    },
  );
}
