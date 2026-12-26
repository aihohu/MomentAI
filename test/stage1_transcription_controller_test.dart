import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/asr/sherpa_onnx_transcription_provider.dart';
import 'package:momentai/core/asr/stage1_transcription_controller.dart';
import 'package:momentai/core/asr/transcription_provider.dart';
import 'package:momentai/core/models/local_model_runtime.dart';
import 'package:momentai/core/session/recording_ports.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/domain/audio/committed_audio_chunk.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/domain/transcript/transcript_segment.dart';
import 'package:momentai/product/full_text_search.dart';
import 'package:momentai/product/session_ai_source.dart';

void main() {
  group('automatic local gap repair', () {
    const id = 'session_stage1';
    const start = 2183200;
    const end = 2353408;
    late _ControllerBridge bridge;
    late _SlowRefinement service;
    late Stage1TranscriptionController controller;
    final gap = TimelineItem.fromMap({
      'type': 'bailian_transcription_gap',
      'sampleOffset': start,
      'payload': {'fromSample': start, 'toSample': end},
    });
    RefinedFullTextDocument result([String text = '只补缺失的这一段。']) =>
        RefinedFullTextDocument.fromMap({
          'sessionId': id,
          'modelId': senseVoiceFullTextModelId,
          'segments': [
            {'startSample': start, 'endSample': end, 'text': text},
          ],
        });
    setUp(() async {
      bridge = _ControllerBridge()..testAudioSamples = 27391951;
      bridge.timelineItems.addAll([
        TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'first',
          'source': 'bailian',
          'isFinal': true,
          'sampleOffset': 2005280,
          'endSample': start,
          'text': '方案甲。',
        }),
        gap,
        TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'last',
          'source': 'bailian',
          'isFinal': true,
          'sampleOffset': 2360448,
          'endSample': 2539648,
          'text': '方案乙。',
        }),
      ]);
      service = _SlowRefinement();
      controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: _ControllerProvider(),
        fullTextRefinementService: service,
      );
      await controller.initialize();
    });
    tearDown(() async {
      controller.dispose();
      await bridge.close();
    });
    Future<void> save({int? stoppedAt, String state = 'completed'}) async {
      bridge.emit(_snapshot(state: 'recording', cloud: true));
      bridge.emit(_snapshot(state: state, cloud: true, stoppedAt: stoppedAt));
      await controller.drainRuntimeEvents();
    }

    test(
      'bounded missing interval only, no re-decoding either final',
      () async {
        final originals = List.of(bridge.timelineItems);
        await save();
        await Future<void>.delayed(Duration.zero);
        expect(controller.gapActivity.running(id), isTrue);
        expect(controller.isSessionFinishing(id), isTrue);
        final request = service.requests.single;
        expect(request.run!.gap, (start: start, end: end));
        final range = request.rangesFor(27391951).single;
        expect((range.startSample, range.endSample), (start, end));
        service.first.complete(result());
        await controller.drainRefinements();
        expect(controller.isSessionFinishing(id), isFalse);
        expect(bridge.persistedEventTypes, [
          'bailian_transcription_gap_filled',
        ]);
        expect(bridge.timelineItems.take(3), originals);
        expect(controller.textRevision(id), 1);
        expect(controller.postRun(id), isNull);
        expect(controller.gapActivity.running(id), isFalse);
        await save();
        await controller.drainRefinements();
        expect(service.requests, hasLength(1));
      },
    );
    for (final cause in [
      'model',
      'empty',
      'new session',
      'late final',
      'commit failure',
      'cancel',
    ]) {
      test('keeps the gap pending on $cause', () async {
        await save();
        await Future<void>.delayed(Duration.zero);
        final run = service.requests.single.run!;
        if (cause == 'new session') {
          bridge.emit(
            _snapshot(state: 'recording', sessionId: 'B', cloud: true),
          );
          await controller.drainRuntimeEvents();
          expect(run.cancelled, isTrue);
        }
        if (cause == 'cancel') run.cancel();
        if (cause == 'late final') {
          bridge.timelineItems.add(
            TimelineItem.fromMap({
              'kind': 'transcript',
              'source': 'bailian',
              'isFinal': true,
              'sampleOffset': start,
              'endSample': end,
              'text': '晚到的云端定稿。',
            }),
          );
        }
        if (cause == 'commit failure') bridge.failGapCommit = true;
        if (cause == 'model') {
          service.first.completeError(
            PostTranscriptionError(PostTranscriptionIssue.missingModel),
          );
        } else {
          service.first.complete(result(cause == 'empty' ? '。' : '本机结果'));
        }
        await controller.drainRefinements();
        expect(bridge.persistedEventTypes, isEmpty);
        expect(controller.textRevision(id), 0);
        expect(controller.isSessionFinishing(id), isFalse);
        expect(controller.postRun(id), isNull);
        if (cause == 'empty') {
          expect(
            controller.gapActivity.issue(id, (start: start, end: end)),
            PostTranscriptionIssue.noGapSpeech,
          );
        }
      });
    }
    test('a silent gap stays pending while the next one is repaired', () async {
      bridge.timelineItems.add(
        TimelineItem.fromMap({
          'type': 'bailian_transcription_gap',
          'sampleOffset': 0,
          'payload': {'fromSample': 0, 'toSample': 16000},
        }),
      );
      service.nextResult = result();
      final observed = <int?>[];
      controller.gapActivity.addListener(() {
        observed.add(controller.postRun(id)?.gapStartSample);
      });
      await save();
      await Future<void>.delayed(Duration.zero);
      service.first.completeError(
        PostTranscriptionError(PostTranscriptionIssue.noGapSpeech),
      );
      await controller.drainRefinements();
      expect(observed, [0, start, null]);
      expect(
        controller.gapActivity.issue(id, (start: 0, end: 16000)),
        PostTranscriptionIssue.noGapSpeech,
      );
      expect(controller.textRevision(id), 1);
      expect(bridge.persistedEventTypes, ['bailian_transcription_gap_filled']);
      expect(bridge.timelineItems.last.sampleOffset, start);
    });

    test('repairs the cloud gap before refining only the local tail', () async {
      const cut = 2600000;
      bridge.emit(_snapshot(state: 'recording', cloud: true));
      for (final state in ['recording', 'completed']) {
        bridge.emit(_snapshot(state: state, cloud: true, localFrom: cut));
      }
      await controller.drainRuntimeEvents();
      await Future<void>.delayed(Duration.zero);
      expect(service.requests.single.run!.gap, (start: start, end: end));
      service.first.complete(result());
      await controller.drainRefinements();
      expect(service.requests, hasLength(2));
      final tail = service.requests.last;
      expect(tail.run, isNull);
      expect(tail.rangesFor(27391951).first.startSample, cut);
      expect(controller.textRevision(id), 2);
      expect(controller.gapActivity.running(id), isFalse);
      expect(controller.isSessionFinishing(id), isFalse);
    });

    test(
      'explicit stop, damaged capture and silent cloud never trigger whole ASR',
      () async {
        await save(stoppedAt: start);
        await save(state: 'completed_with_gaps');
        bridge.timelineItems.clear();
        await save();
        await controller.drainRefinements();
        expect(service.requests, isEmpty);
        expect(bridge.requestedAfterSamples, isEmpty);
      },
    );
  });

  test(
    'an unavailable model does not pin the failed provider initialization',
    () async {
      final files = _UnavailableRealtimeFiles();
      final provider = SherpaOnnxTranscriptionProvider(modelResolver: files);
      addTearDown(provider.dispose);
      final first = provider.initialize();
      expect(identical(first, provider.initialize()), isTrue);
      await expectLater(first, throwsStateError);
      await expectLater(provider.initialize(), throwsStateError);
      expect(files.reads, 2);
    },
  );

  test(
    'one audio-only capture bypasses live, automatic post-processing and recovery catch-up',
    () async {
      final bridge = _ControllerBridge();
      final provider = _ControllerProvider();
      final refinement = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
        fullTextRefinementService: refinement,
        shouldWarmUpRealtime: () async => false,
      );
      await controller.initialize();
      for (final state in ['recording', 'paused', 'recording', 'completed']) {
        bridge.emit(
          _snapshot(state: state, recordingOnly: true, chunk: _chunk(0)),
        );
      }
      await controller.drainRuntimeEvents();
      expect(controller.activeSessionId, isNull);
      expect(controller.hasActiveWork, isFalse);
      expect(provider.initializeCount, 0);
      expect(provider.startCount, 0);
      expect(provider.endCount, 0);
      expect(provider.liveStarts, isEmpty);
      expect(controller.hasPendingRefinements, isFalse);
      bridge.timelineItems.add(
        TimelineItem.fromMap({
          'kind': 'event',
          'type': 'session_started',
          'payload': {'recordingOnly': true},
        }),
      );
      final outcome = await controller.recoverSessionTranscription(
        sessionId: 'session_stage1',
        directory: '/tmp/stage1',
      );
      expect(outcome.recordingOnly, isTrue);
      expect(provider.catchUpChunks, isEmpty);
      expect(provider.startCount, 0);
      expect(controller.hasPendingRefinements, isFalse);
      bridge.emit(_snapshot(state: 'recording', sessionId: 'next'));
      await controller.drainRuntimeEvents();
      expect(provider.startCount, 1);
      controller.dispose();
      await bridge.close();
    },
  );

  test(
    'saved Bailian final sentences bypass automatic local refinement',
    () async {
      final bridge = _ControllerBridge()
        ..timelineItems.add(
          TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 's1',
            'source': 'bailian',
            'isFinal': true,
            'text': '终稿。',
            'sampleOffset': 0,
            'endSample': 15000,
          }),
        );
      final refinement = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: _ControllerProvider(),
        fullTextRefinementService: refinement,
      );
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording', cloud: true));
      bridge.emit(_snapshot(state: 'completed', cloud: true));
      await controller.drainRuntimeEvents();
      expect(controller.timeline.single.text, '终稿。');
      expect(controller.hasPendingRefinements, isFalse);
      expect(refinement.requests, isEmpty);
      expect(bridge.requestedAfterSamples, isEmpty);
      controller.dispose();
      await bridge.close();
    },
  );

  for (final locks in [0, 2, 3]) {
    test(
      'cloud finalization never reuses another timeline after $locks locks',
      () async {
        final bridge = _ControllerBridge();
        final service = _SlowRefinement();
        service.first.complete(
          RefinedFullTextDocument.fromMap({'sessionId': 'b'}),
        );
        final controller = Stage1TranscriptionController(
          bridge: bridge,
          provider: _ControllerProvider(),
          fullTextRefinementService: service,
        );
        addTearDown(bridge.close);
        addTearDown(controller.dispose);
        await controller.initialize();
        for (final id in ['a', 'b']) {
          bridge.timelineItems
            ..clear()
            ..add(_cloudSentence(id));
          bridge.timelineFailuresRemaining = id == 'b' ? locks : 0;
          bridge.emit(
            _snapshot(state: 'recording', sessionId: id, cloud: true),
          );
          bridge.emit(
            _snapshot(state: 'completed', sessionId: id, cloud: true),
          );
          if (id == 'b') {
            bridge.emit(
              _snapshot(state: 'recording', sessionId: 'c', cloud: true),
            );
          }
          await controller.drainRuntimeEvents();
        }
        await controller.drainRefinements();
        expect(bridge.timelineCallCount, locks == 0 ? 2 : 4);
        expect(service.requests, isEmpty);
        expect(controller.activeSessionId, 'c');
        expect(controller.timeline, isEmpty);
        expect(controller.textRevision('b'), 0);
      },
    );
  }

  test('cloud-to-local fallback uses B while C is already recording', () async {
    final bridge = _ControllerBridge()..timelineItems.add(_cloudSentence('a'));
    final service = _SlowRefinement();
    final controller = Stage1TranscriptionController(
      bridge: bridge,
      provider: _ControllerProvider(),
      fullTextRefinementService: service,
    );
    addTearDown(bridge.close);
    addTearDown(controller.dispose);
    await controller.initialize();
    bridge.emit(_snapshot(state: 'recording', sessionId: 'a', cloud: true));
    bridge.emit(_snapshot(state: 'completed', sessionId: 'a', cloud: true));
    await controller.drainRuntimeEvents();
    final saved = [_cloudSentence('b')];
    bridge.timelineItems
      ..clear()
      ..addAll(saved);
    bridge.emit(_snapshot(state: 'recording', sessionId: 'b', cloud: true));
    for (final state in ['recording', 'completed']) {
      bridge.emit(
        _snapshot(state: state, sessionId: 'b', cloud: true, localFrom: 16000),
      );
    }
    bridge.emit(_snapshot(state: 'recording', sessionId: 'c'));
    await controller.drainRuntimeEvents();
    expect(controller.activeSessionId, 'c');
    final request = service.requests.single;
    expect(request.sessionId, 'b');
    expect(request.localFromSample, 16000);
    expect(request.directory, '/tmp/b');
    expect(request.timeline.single.eventId, 'segment_b');
    expect(request.chunks.map((c) => c.sessionId), everyElement('b'));

    // Exercise the real fallback projection without a model or actual audio.
    final sources = refinementTimelineSources(request.timeline);
    final projection = projectRefinedTimeline(
      canonicalTokens: const [],
      sources: sources,
    );
    final fullText = composeProjectedRefinedFullText(
      projection: projection,
      canonicalTokens: const [],
      sources: sources,
    );
    final document = RefinedFullTextDocument.fromMap({
      'sessionId': request.sessionId,
      'sourceAudioSamples': request.chunks.last.endSample,
      'sourceTimelineFingerprint': sourceTimelineFingerprint(sources),
      'composerVersion': refinedTimelineComposerVersion,
      'timelineProjection': projection.map((s) => s.toMap()).toList(),
      'fullText': fullText,
    });
    service.first.complete(document);
    await controller.drainRefinements();
    expect(document.fullText, 'source-b');
    expect(document.timelineProjection.single.fallback, isTrue);
    expect(document.toMap().toString(), isNot(contains('source-a')));
    final result = FullTextRefinementSnapshot(
      status: FullTextRefinementStatus.ready,
      document: RefinedFullTextDocument.fromMap(document.toMap()),
    );
    expect(
      projectFullTextForSearch(
        sessionId: 'b',
        timeline: saved,
        refinement: result,
      ).text,
      'source-b',
    );
    final ai = sessionAiSource(
      session: SessionSummary.fromMap({
        'state': 'completed',
        'sessionId': 'b',
        'directory': '/tmp/b',
        'durationSamples': 48000,
      }),
      timeline: saved,
      refinement: result,
    );
    expect(ai.text, 'source-b');
    expect(ai.segments.single.text, 'source-b');
    expect(controller.activeSessionId, 'c');
  });

  test(
    'a late read, terminal event and partial cannot replace a newer session',
    () async {
      final bridge = _ControllerBridge()
        ..timelineItems.add(_cloudSentence('a'));
      final provider = _ControllerProvider();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
      );
      addTearDown(bridge.close);
      addTearDown(controller.dispose);
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording', sessionId: 'a', cloud: true));
      bridge.emit(_snapshot(state: 'completed', sessionId: 'a', cloud: true));
      await controller.drainRuntimeEvents();
      final delay = Completer<List<TimelineItem>>();
      bridge.nextRead = delay;
      final oldRead = controller.refreshTimeline('/tmp/a');
      bridge.emit(_snapshot(state: 'recording', sessionId: 'b'));
      await controller.drainRuntimeEvents();
      bridge.emit(_snapshot(state: 'completed', sessionId: 'a'));
      provider._partials.add(
        const TranscriptPartial(
          sessionId: 'a',
          startSample: 0,
          endSample: 10,
          text: 'late partial',
        ),
      );
      delay.complete([_cloudSentence('a')]);
      await oldRead;
      await controller.drainRuntimeEvents();
      expect(controller.activeSessionId, 'b');
      expect(controller.activeDirectory, '/tmp/b');
      expect(controller.partial, isNull);
      expect(controller.timeline, isEmpty);
      expect(provider.endCount, 0);
    },
  );

  test(
    'repeated timeline read failures defer local refinement until a fresh read',
    () async {
      final bridge = _ControllerBridge()
        ..timelineItems.add(_cloudSentence('a'));
      final service = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: _ControllerProvider(),
        fullTextRefinementService: service,
      );
      addTearDown(bridge.close);
      addTearDown(controller.dispose);
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording', sessionId: 'a', cloud: true));
      bridge.emit(_snapshot(state: 'completed', sessionId: 'a', cloud: true));
      await controller.drainRuntimeEvents();
      bridge.timelineItems
        ..clear()
        ..add(_cloudSentence('b'));
      bridge.timelineFailuresRemaining = 6;
      bridge.emit(_snapshot(state: 'recording', sessionId: 'b', cloud: true));
      bridge.emit(
        _snapshot(
          state: 'recording',
          sessionId: 'b',
          cloud: true,
          localFrom: 16000,
        ),
      );
      bridge.emit(
        _snapshot(
          state: 'completed',
          sessionId: 'b',
          cloud: true,
          localFrom: 16000,
        ),
      );
      await controller.drainRuntimeEvents();
      expect(service.requests, isEmpty);
      expect(controller.error, isNotNull);
      expect(controller.isRefinementPending('b'), isFalse);
      Future<void> retry() =>
          controller.refineSavedSession(sessionId: 'b', directory: '/tmp/b');
      await expectLater(retry(), throwsStateError);
      expect(service.requests, isEmpty);
      service.first.complete(
        RefinedFullTextDocument.fromMap({'sessionId': 'b'}),
      );
      await retry();
      final request = service.requests.single;
      expect(request.sessionId, 'b');
      expect(
        request.chunks.every(
          (c) => c.sessionId == 'b' && c.directory == '/tmp/b',
        ),
        isTrue,
      );
      expect(request.timeline.single.eventId, 'segment_b');
      expect(request.timeline.single.text, 'source-b');
    },
  );

  test(
    'switching cloud to local mid-chunk begins at the exact sample and survives pause',
    () async {
      final bridge = _ControllerBridge();
      final provider = _ControllerProvider();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
      );
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording', cloud: true));
      bridge.emit(_snapshot(state: 'recording', cloud: true, chunk: _chunk(0)));
      bridge.emit(
        _snapshot(
          state: 'recording',
          cloud: true,
          localFrom: 22000,
          event: 'cloud_audio_stopped',
        ),
      );
      bridge.emit(
        _snapshot(
          state: 'recording',
          cloud: true,
          localFrom: 22000,
          chunk: _chunk(1),
        ),
      );
      bridge.emit(_snapshot(state: 'paused', cloud: true, localFrom: 22000));
      bridge.emit(
        _snapshot(
          state: 'recording',
          cloud: true,
          localFrom: 22000,
          chunk: _chunk(2),
        ),
      );
      bridge.emit(_snapshot(state: 'completed', cloud: true, localFrom: 22000));
      await controller.drainRuntimeEvents();
      expect(provider.liveStarts, [22000]);
      expect(provider.catchUpChunks.first.startSample, 22000);
      expect(provider.catchUpChunks.first.fileStartSample, 16000);
      expect(controller.activeSessionId, isNull);
      controller.dispose();
      await bridge.close();
    },
  );

  test(
    'slow refinement cannot block the next recording and failures do not poison the queue',
    () async {
      final bridge = _ControllerBridge();
      final provider = _ControllerProvider();
      final service = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
        fullTextRefinementService: service,
      );
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording'));
      bridge.emit(_snapshot(state: 'completed'));
      await controller.drainRuntimeEvents().timeout(const Duration(seconds: 2));
      expect(controller.activeSessionId, isNull);
      expect(controller.isSessionFinishing('session_stage1'), isTrue);
      expect(controller.hasActiveWork, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(service.requests.single.sessionId, 'session_stage1');
      final gateway = ProductSessionExperienceGateway(
        _UnusedMedia(),
        transcriptionController: controller,
      );
      expect(
        gateway.transcriptionPhase('session_stage1'),
        TranscriptionPhase.refining,
      );
      expect(gateway.transcriptionPhase('other'), TranscriptionPhase.idle);
      bridge.emit(_snapshot(state: 'recording', sessionId: 'second'));
      bridge.emit(
        _snapshot(
          state: 'recording',
          sessionId: 'second',
          chunk: const CommittedAudioChunk(
            sessionId: 'second',
            directory: '/tmp/second',
            index: 0,
            path: '/tmp/second/audio/chunk_0.pcm',
            startSample: 0,
            endSample: 16000,
            sampleRate: 16000,
          ),
        ),
      );
      await controller.drainRuntimeEvents().timeout(const Duration(seconds: 2));
      expect(controller.activeSessionId, 'second');
      expect(provider.liveChunkIndexes, [0]);
      expect(
        gateway.transcriptionPhase('second'),
        TranscriptionPhase.transcribing,
      );
      service.first.completeError(StateError('test refinement failure'));
      await controller.drainRefinements();
      expect(controller.isSessionFinishing('session_stage1'), isFalse);
      expect(controller.activeSessionId, 'second');
      bridge.emit(_snapshot(state: 'completed', sessionId: 'second'));
      await controller.drainRuntimeEvents();
      await controller.drainRefinements();
      expect(service.requests.map((r) => r.sessionId), [
        'session_stage1',
        'second',
      ]);
      expect(controller.hasPendingRefinements, isFalse);
      controller.dispose();
      await bridge.close();
    },
  );

  test(
    'a second saved recording reports queued refinement until its turn',
    () async {
      final bridge = _ControllerBridge();
      final service = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: _ControllerProvider(),
        fullTextRefinementService: service,
      );
      final gateway = ProductSessionExperienceGateway(
        _UnusedMedia(),
        transcriptionController: controller,
      );
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording'));
      bridge.emit(_snapshot(state: 'completed'));
      await controller.drainRuntimeEvents();
      bridge.emit(_snapshot(state: 'recording', sessionId: 'second'));
      bridge.emit(_snapshot(state: 'completed', sessionId: 'second'));
      await controller.drainRuntimeEvents();
      expect(
        gateway.transcriptionPhase('session_stage1'),
        TranscriptionPhase.refining,
      );
      expect(
        gateway.transcriptionPhase('second'),
        TranscriptionPhase.waitingForRefinement,
      );
      service.first.completeError(StateError('test failure'));
      await controller.drainRefinements();
      expect(
        gateway.transcriptionPhase('session_stage1'),
        TranscriptionPhase.idle,
      );
      expect(gateway.transcriptionPhase('second'), TranscriptionPhase.idle);
      controller.dispose();
      await bridge.close();
    },
  );

  for (final fail in [false, true]) {
    test('gap repair commits a whole event once; cancelled=$fail', () async {
      final bridge = _ControllerBridge();
      final service = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: _ControllerProvider(),
        fullTextRefinementService: service,
      );
      addTearDown(() async {
        controller.dispose();
        await bridge.close();
      });
      bridge.timelineItems.add(
        TimelineItem.fromMap({
          'kind': 'event',
          'type': 'bailian_transcription_gap',
          'sampleOffset': 16000,
          'payload': {'fromSample': 16000, 'toSample': 32000},
        }),
      );
      final run = PostTranscriptionRun.forGap(PostLanguage.en, 16000, 32000);
      final job = controller.refineSavedSession(
        sessionId: 'session_stage1',
        directory: '/tmp/session_stage1',
        run: run,
      );
      while (service.requests.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      if (fail) run.cancel();
      service.first.complete(
        RefinedFullTextDocument.fromMap({
          'sessionId': 'session_stage1',
          'modelId': senseVoiceFullTextModelId,
          'segments': [
            {
              'startSample': 16000,
              'endSample': 32000,
              'text': 'selected interval',
            },
          ],
        }),
      );
      if (fail) {
        await expectLater(job, throwsA(isA<PostTranscriptionCancelled>()));
        expect(bridge.persistedEventTypes, isEmpty);
        expect(controller.textRevision('session_stage1'), 0);
      } else {
        await job;
        await controller.refineSavedSession(
          sessionId: 'session_stage1',
          directory: '/tmp/session_stage1',
          run: PostTranscriptionRun.forGap(PostLanguage.en, 16000, 32000),
        );
        expect(bridge.persistedEventTypes, [
          'bailian_transcription_gap_filled',
        ]);
        expect(controller.textRevision('session_stage1'), 1);
        expect(service.requests, hasLength(1));
        expect(bridge.timelineItems.last.payload['segments'], [
          {
            'startSample': 16000,
            'endSample': 32000,
            'text': 'selected interval',
          },
        ]);
      }
    });
  }

  test(
    'manual refinement uses saved sources without live ASR and blocks duplicate requests',
    () async {
      final bridge = _ControllerBridge();
      final provider = _ControllerProvider();
      final service = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
        fullTextRefinementService: service,
      );
      final original = TimelineItem.fromMap({
        'kind': 'transcript',
        'segmentId': 'saved',
        'sampleOffset': 16000,
        'endSample': 32000,
        'text': 'Saved source',
      });
      bridge.timelineItems.add(original);
      controller.timeline = [
        TimelineItem.fromMap({'text': 'Unrelated recording'}),
      ];
      final job = controller.refineSavedSession(
        sessionId: 'saved',
        directory: '/tmp/saved',
        forceRebuild: true,
      );
      final result = expectLater(job, throwsStateError);
      expect(controller.isRefinementPending('saved'), isTrue);
      await expectLater(
        controller.refineSavedSession(
          sessionId: 'saved',
          directory: '/tmp/saved',
        ),
        throwsStateError,
      );
      await Future<void>.delayed(Duration.zero);
      expect(service.requests.single.timeline.single, same(original));
      expect(service.requests.single.forceRebuild, isTrue);
      expect(provider.initializeCount, 0);
      expect(provider.startCount, 0);
      expect(bridge.persistedEventTypes, isEmpty);
      expect(controller.activeSessionId, isNull);
      service.first.completeError(StateError('simulated failure'));
      await result;
      await controller.drainRefinements();
      expect(controller.isSessionFinishing('saved'), isFalse);
      expect(bridge.timelineItems, [original]);
      await controller.refineSavedSession(
        sessionId: 'saved',
        directory: '/tmp/saved',
      );
      expect(service.requests, hasLength(2));
      controller.activeSessionId = 'recording';
      await expectLater(
        controller.refineSavedSession(
          sessionId: 'saved',
          directory: '/tmp/saved',
        ),
        throwsStateError,
      );
      controller.dispose();
      await bridge.close();
    },
  );

  test('repairs a UTF-8 byte-fallback character split at an endpoint', () {
    final oneByteThenTwo = repairUtf8ByteFallbackBoundary(
      previousText: '字斟句�',
      previousTokens: const ['▁字', '▁斟', '▁句', '<0xE9>'],
      nextText: '��就是因为',
      nextTokens: const ['<0x85>', '<0x8C>', '▁就', '▁是'],
    );
    final twoBytesThenOne = repairUtf8ByteFallbackBoundary(
      previousText: '对��',
      previousTokens: const ['▁对', '<0xE7>', '<0x9F>'],
      nextText: '�铁生',
      nextTokens: const ['<0xB3>', '▁铁', '▁生'],
    );

    expect(oneByteThenTwo?.previousText, '字斟句酌');
    expect(oneByteThenTwo?.nextText, '就是因为');
    expect(twoBytesThenOne?.previousText, '对石');
    expect(twoBytesThenOne?.nextText, '铁生');
  });

  test('does not guess a malformed boundary without valid byte tokens', () {
    final result = repairUtf8ByteFallbackBoundary(
      previousText: '上一段�',
      previousTokens: const ['▁上', '<0xFF>'],
      nextText: '�下一段',
      nextTokens: const ['<0xFF>', '▁下'],
    );

    expect(result, isNull);
  });

  test('initialization callers join the same model-loading future', () async {
    final bridge = _ControllerBridge();
    final provider = _ControllerProvider(pauseInitialization: true);
    final controller = Stage1TranscriptionController(
      bridge: bridge,
      provider: provider,
    );

    final first = controller.initialize();
    final second = controller.initialize();
    expect(identical(first, second), isTrue);
    expect(provider.initializeCount, 1);
    provider.completeInitialization();
    await Future.wait([first, second]);

    controller.dispose();
    await bridge.close();
  });

  test('a committed Chunk can expose an exact suffix without replay', () {
    final chunk = _chunk(1);
    final suffix = chunk.sliceFrom(24000);

    expect(suffix.startSample, 24000);
    expect(suffix.endSample, 32000);
    expect(suffix.fileStartSample, 16000);
    expect(suffix.sampleCount, 8000);
    expect(suffix.toMessage()['fileStartSample'], 16000);
  });

  test(
    'reattaching to a live recorder catches up from durable text on stop',
    () async {
      final bridge = _ControllerBridge()
        ..timelineItems.add(
          TimelineItem.fromMap({
            'kind': 'transcript',
            'sampleOffset': 0,
            'endSample': 24000,
            'text': '已保存文字',
            'startMs': 0,
            'endMs': 1500,
          }),
        );
      final provider = _ControllerProvider(emitCatchUpSegment: true);
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
      );
      await controller.initialize();
      bridge.emit(
        CaptureSnapshot.fromMap({
          'state': 'recording',
          'sessionId': 'session_stage1',
          'directory': '/tmp/session_stage1',
          'committedMs': 3000,
          'capturedMs': 3000,
        }),
      );
      await controller.drainRuntimeEvents();
      expect(controller.catchUpRequired, isTrue);
      expect(controller.timeline.single.text, '已保存文字');
      bridge.emit(_snapshot(state: 'completed'));
      await controller.drainRuntimeEvents();
      expect(provider.catchUpChunks.first.startSample, 24000);
      expect(provider.catchUpChunks.last.endSample, 48000);
      expect(controller.catchUpRequired, isFalse);
      expect(controller.activeSessionId, isNull);
      controller.dispose();
      await bridge.close();
    },
  );

  for (final failedStart in [16000, 24000, 32000, 40000]) {
    test(
      'stop-time catch-up cannot advance past a failed write at $failedStart',
      () async {
        final bridge = _ControllerBridge()
          ..timelineItems.add(_cloudSentence('prefix'))
          ..failCommitOnceAt = failedStart;
        addTearDown(bridge.close);
        final controller = Stage1TranscriptionController(
          bridge: bridge,
          provider: _MultiSegmentRecovery(),
        );
        await controller.initialize();
        bridge.emit(_snapshot(state: 'recording'));
        for (var i = 0; i < 3; i++) {
          bridge.emit(_snapshot(state: 'recording', chunk: _chunk(i)));
        }
        bridge.emit(_snapshot(state: 'completed', event: 'session_stopped'));
        await controller.drainRuntimeEvents();
        expect(bridge.persistedEventTypes, ['asr_catchup_started']);
        expect(bridge.writeAttempts, [
          for (int p = 16000; p <= failedStart; p += 8000) p,
        ]);
        expect(controller.catchUpRequired, isTrue);
        expect(controller.error, isNotNull);
        expect(controller.hasIncompleteTranscript('session_stage1'), isTrue);
        controller.dispose();

        Future<RecoveryTranscriptionResult> restart() async {
          final next = Stage1TranscriptionController(
            bridge: bridge,
            provider: _MultiSegmentRecovery(),
          );
          try {
            return await next.recoverSessionTranscription(
              sessionId: 'session_stage1',
              directory: '/tmp/session_stage1',
            );
          } finally {
            next.dispose();
          }
        }

        bridge.failCommitOnceAt = failedStart;
        await expectLater(restart(), throwsStateError);
        expect(
          bridge.persistedEventTypes,
          isNot(contains('asr_recovery_catchup_completed')),
        );
        final recovered = await restart();
        expect(recovered.fromSample, failedStart);
        expect(recovered.toSample, 48000);
        expect((await restart()).didCatchUp, isFalse);
        expect(
          bridge.timelineItems
              .where((i) => i.isTranscript)
              .map((i) => i.sampleOffset),
          [0, 16000, 24000, 32000, 40000],
        );
        expect(bridge.requestedAfterSamples, [
          16000,
          failedStart,
          failedStart,
          48000,
        ]);
      },
    );
  }

  test(
    'a failed live write blocks later segments, refinement and catch-up completion',
    () async {
      final bridge = _ControllerBridge()..failCommitOnceAt = 0;
      final provider = _ControllerProvider();
      final refinement = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
        fullTextRefinementService: refinement,
      );
      addTearDown(bridge.close);
      addTearDown(controller.dispose);
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording', chunk: _chunk(0)));
      bridge.emit(_snapshot(state: 'recording', chunk: _chunk(1)));
      await controller.drainRuntimeEvents();
      for (final start in [0, 8000]) {
        provider._segments.add(
          TranscriptSegment(
            sessionId: 'session_stage1',
            directory: '/tmp/session_stage1',
            segmentId: 'live_$start',
            startSample: start,
            endSample: start + 8000,
            text: 'final',
            rawText: 'final',
            language: 'en',
            source: 'sherpa_onnx',
            modelId: 'test',
            isFinal: true,
          ),
        );
      }
      bridge.emit(_snapshot(state: 'completed'));
      await controller.drainRuntimeEvents();
      expect(bridge.writeAttempts, [0]);
      expect(bridge.persistedEventTypes, isEmpty);
      expect(controller.catchUpRequired, isTrue);
      expect(refinement.requests, isEmpty);
    },
  );

  test(
    'a partial live transcript is blocked until a full retry succeeds',
    () async {
      const id = 'session_stage1';
      final bridge = _ControllerBridge()..failCommitOnceAt = 24000;
      final provider = _MultiSegmentRecovery();
      final service = _SlowRefinement();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
        fullTextRefinementService: service,
      );
      final gateway = ProductSessionExperienceGateway(
        _UnusedMedia(),
        transcriptionController: controller,
      );
      addTearDown(bridge.close);
      addTearDown(controller.dispose);
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording'));
      await controller.drainRuntimeEvents();
      await provider.transcribeCommittedChunks([_chunk(1), _chunk(2)]);
      bridge.emit(_snapshot(state: 'completed'));
      await controller.drainRuntimeEvents();
      expect(bridge.writeAttempts, [16000, 24000]);
      expect(bridge.timelineItems.single.text, 'segment 16000');
      expect(gateway.transcriptionPhase(id), TranscriptionPhase.incomplete);
      expect(gateway.isTranscriptionFinishing(id), isFalse);
      expect(service.requests, isEmpty);

      bridge.emit(
        _snapshot(state: 'recording', sessionId: 'next', recordingOnly: true),
      );
      await controller.drainRuntimeEvents();
      expect(
        gateway.transcriptionPhase('next'),
        TranscriptionPhase.transcribing,
      );
      expect(gateway.transcriptionPhase(id), TranscriptionPhase.incomplete);
      bridge.emit(
        _snapshot(state: 'completed', sessionId: 'next', recordingOnly: true),
      );
      await controller.drainRuntimeEvents();
      expect(gateway.transcriptionPhase('next'), TranscriptionPhase.idle);

      Future<void> retry(PostTranscriptionRun run) => gateway.refineFullText(
        sessionId: id,
        directory: '/tmp/$id',
        run: run,
      );
      await expectLater(
        retry(PostTranscriptionRun(PostLanguage.auto)..cancel()),
        throwsA(isA<PostTranscriptionCancelled>()),
      );
      expect(gateway.transcriptionPhase(id), TranscriptionPhase.incomplete);
      bridge.timelineFailuresRemaining = 3;
      await expectLater(
        retry(PostTranscriptionRun(PostLanguage.auto)),
        throwsStateError,
      );
      expect(gateway.transcriptionPhase(id), TranscriptionPhase.incomplete);

      final job = retry(PostTranscriptionRun(PostLanguage.auto));
      expect(gateway.transcriptionPhase(id).isProcessing, isTrue);
      service.first.complete(
        RefinedFullTextDocument.fromMap({
          'sessionId': id,
          'fullText': 'Complete text',
          'sourceAudioSamples': 48000,
        }),
      );
      await job;
      expect(service.requests.single.forceRebuild, isTrue);
      expect(gateway.transcriptionPhase(id), TranscriptionPhase.idle);
    },
  );

  test(
    'successful recovery clears only the failed transcription it covers',
    () async {
      const id = 'session_stage1';
      final bridge = _ControllerBridge()..failCommitOnceAt = 24000;
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: _MultiSegmentRecovery(),
      );
      addTearDown(bridge.close);
      addTearDown(controller.dispose);
      Future<RecoveryTranscriptionResult> recover() => controller
          .recoverSessionTranscription(sessionId: id, directory: '/tmp/$id');
      await expectLater(recover(), throwsStateError);
      expect(controller.hasIncompleteTranscript(id), isTrue);
      expect((await recover()).fromSample, 24000);
      expect(controller.hasIncompleteTranscript(id), isFalse);
      expect(bridge.writeAttempts, [16000, 24000, 24000, 32000, 40000]);
    },
  );

  test(
    'a decoded silent tail needs no synthetic transcript and recovers only once',
    () async {
      final bridge = _ControllerBridge()
        ..timelineItems.add(_cloudSentence('prefix'));
      final provider = _ControllerProvider();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
      );
      addTearDown(bridge.close);
      addTearDown(controller.dispose);
      Future<RecoveryTranscriptionResult> recover() =>
          controller.recoverSessionTranscription(
            sessionId: 'session_stage1',
            directory: '/tmp/session_stage1',
          );
      expect((await recover()).toSample, 48000);
      expect((await recover()).didCatchUp, isFalse);
      expect(bridge.requestedAfterSamples, [16000, 48000]);
      expect(bridge.writeAttempts, isEmpty);
      expect(bridge.timelineItems.where((i) => i.isTranscript), hasLength(1));
      expect(controller.catchUpRequired, isFalse);
    },
  );

  for (final failedStart in [24000, 32000, 40000]) {
    test(
      'recovery resumes from first failed write at $failedStart on restart',
      () async {
        final bridge = _ControllerBridge()
          ..failCommitOnceAt = failedStart
          ..timelineItems.add(
            TimelineItem.fromMap({
              'kind': 'transcript',
              'sampleOffset': 0,
              'endSample': 24000,
              'text': 'original',
            }),
          );
        addTearDown(bridge.close);
        Future<RecoveryTranscriptionResult> recover() async {
          final controller = Stage1TranscriptionController(
            bridge: bridge,
            provider: _MultiSegmentRecovery(),
          );
          try {
            return await controller.recoverSessionTranscription(
              sessionId: 'session_stage1',
              directory: '/tmp/session_stage1',
            );
          } finally {
            controller.dispose();
          }
        }

        await expectLater(recover(), throwsStateError);
        expect(bridge.persistedEventTypes, ['asr_recovery_catchup_started']);
        expect(
          bridge.timelineItems.where((row) => row.isTranscript).last.endSample,
          failedStart,
        );
        final second = await recover();
        expect(second.fromSample, failedStart);
        expect(second.toSample, 48000);
        expect((await recover()).didCatchUp, isFalse);
        expect(
          bridge.timelineItems
              .where((row) => row.isTranscript)
              .map((row) => row.sampleOffset),
          [0, 24000, 32000, 40000],
        );
        expect(bridge.requestedAfterSamples, [24000, failedStart, 48000]);
      },
    );
  }

  test('recovered Session catch-up is exact and durably idempotent', () async {
    final bridge = _ControllerBridge()
      ..timelineItems.add(
        TimelineItem.fromMap({
          'kind': 'transcript',
          'eventId': 'segment_before_crash',
          'sampleOffset': 0,
          'endSample': 24000,
          'startMs': 0,
          'endMs': 1500,
          'text': '崩溃前转写',
        }),
      );
    final provider = _ControllerProvider(emitCatchUpSegment: true);
    final controller = Stage1TranscriptionController(
      bridge: bridge,
      provider: provider,
    );

    final first = await controller.recoverSessionTranscription(
      sessionId: 'session_stage1',
      directory: '/tmp/session_stage1',
    );

    expect(first.didCatchUp, isTrue);
    expect(first.fromSample, 24000);
    expect(first.toSample, 48000);
    expect(provider.catchUpChunks.map((chunk) => chunk.index), [1, 2]);
    expect(provider.catchUpChunks.first.startSample, 24000);
    expect(provider.catchUpChunks.first.fileStartSample, 16000);
    expect(provider.startCount, 1);
    expect(provider.endCount, 1);
    expect(bridge.persistedEventTypes, [
      'asr_recovery_catchup_started',
      'asr_recovery_catchup_completed',
    ]);
    expect(controller.timeline.where((item) => item.isTranscript).length, 2);
    expect(controller.activeSessionId, isNull);

    final second = await controller.recoverSessionTranscription(
      sessionId: 'session_stage1',
      directory: '/tmp/session_stage1',
    );

    expect(second.didCatchUp, isFalse);
    expect(second.fromSample, 48000);
    expect(provider.startCount, 1);
    expect(provider.endCount, 1);
    expect(bridge.persistedEventTypes.length, 2);
    expect(bridge.requestedAfterSamples, [24000, 48000]);
    expect(controller.timeline.length, bridge.timelineItems.length);
    // First recovery reads once before catch-up and once after all segment
    // commits. The idempotent second recovery needs only its initial read.
    expect(bridge.timelineCallCount, 3);

    controller.dispose();
    await bridge.close();
  });

  test(
    'recovery durably closes ASR when existing transcripts reach high-water',
    () async {
      final bridge = _ControllerBridge()
        ..timelineItems.add(
          TimelineItem.fromMap({
            'kind': 'transcript',
            'eventId': 'segment_complete_before_crash',
            'sampleOffset': 0,
            'endSample': 48000,
            'startMs': 0,
            'endMs': 3000,
            'text': '崩溃前已经完成的转写',
          }),
        );
      final provider = _RecoveryAwareControllerProvider();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
      );

      final first = await controller.recoverSessionTranscription(
        sessionId: 'session_stage1',
        directory: '/tmp/session_stage1',
      );

      expect(first.didCatchUp, isFalse);
      expect(first.fromSample, 48000);
      expect(provider.reconciledHighWater, 48000);
      expect(provider.reconciledFinalSegmentCount, 1);
      expect(provider.startCount, 0);
      expect(provider.endCount, 0);
      expect(bridge.persistedEventTypes, [
        'asr_recovery_catchup_started',
        'asr_recovery_catchup_completed',
      ]);

      final second = await controller.recoverSessionTranscription(
        sessionId: 'session_stage1',
        directory: '/tmp/session_stage1',
      );

      expect(second.didCatchUp, isFalse);
      expect(provider.reconcileCount, 1);
      expect(bridge.persistedEventTypes, hasLength(2));

      controller.dispose();
      await bridge.close();
    },
  );

  test(
    'timeline retries a transient database lock and clears stale warning',
    () async {
      final bridge = _ControllerBridge()..timelineFailuresRemaining = 3;
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: _ControllerProvider(),
      );
      await controller.initialize();

      await controller.refreshTimeline('/tmp/session_stage1');
      expect(controller.error, contains('Database is locked'));
      expect(bridge.timelineCallCount, 3);

      bridge.timelineItems.add(
        TimelineItem.fromMap({
          'kind': 'event',
          'eventId': 'event_after_retry',
          'type': 'session_recovered',
          'sampleOffset': 16000,
        }),
      );
      await controller.refreshTimeline('/tmp/session_stage1');

      expect(controller.error, isNull);
      expect(controller.timeline, hasLength(1));
      expect(bridge.timelineCallCount, 4);

      controller.dispose();
      await bridge.close();
    },
  );

  test('queue overflow becomes a contiguous suffix catch-up on stop', () async {
    final bridge = _ControllerBridge();
    final provider = _ControllerProvider();
    final controller = Stage1TranscriptionController(
      bridge: bridge,
      provider: provider,
    );
    await controller.initialize();

    bridge.emit(_snapshot(state: 'recording'));
    bridge.emit(_snapshot(state: 'recording', chunk: _chunk(0)));
    bridge.emit(_snapshot(state: 'recording', chunk: _chunk(1)));
    bridge.emit(_snapshot(state: 'recording', chunk: _chunk(2)));
    bridge.emit(_snapshot(state: 'completed', event: 'session_stopped'));
    await controller.drainRuntimeEvents();

    expect(provider.liveChunkIndexes, [0, 1]);
    expect(bridge.requestedAfterSample, 16000);
    expect(provider.catchUpChunkIndexes, [1, 2]);
    expect(provider.startCount, 2);
    expect(provider.endCount, 2);
    expect(controller.catchUpRequired, isFalse);

    controller.dispose();
    await bridge.close();
  });

  test('user pause and resume keep one live ASR session open', () async {
    final bridge = _ControllerBridge();
    final provider = _ControllerProvider();
    final controller = Stage1TranscriptionController(
      bridge: bridge,
      provider: provider,
    );
    await controller.initialize();

    bridge.emit(_snapshot(state: 'recording'));
    bridge.emit(_snapshot(state: 'paused', event: 'user_pause_began'));
    bridge.emit(_snapshot(state: 'recording', event: 'user_pause_ended'));
    await controller.drainRuntimeEvents();

    expect(provider.startCount, 1);
    expect(provider.endCount, 0);
    expect(controller.activeSessionId, 'session_stage1');
    expect(controller.catchUpRequired, isFalse);

    bridge.emit(_snapshot(state: 'completed', event: 'session_stopped'));
    await controller.drainRuntimeEvents();

    expect(provider.startCount, 1);
    expect(provider.endCount, 1);
    expect(controller.activeSessionId, isNull);

    controller.dispose();
    await bridge.close();
  });

  test(
    'iOS terminal fallback releases the worker before the next recording',
    () async {
      final bridge = _ControllerBridge();
      final provider = _ControllerProvider();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
      );
      addTearDown(bridge.close);
      addTearDown(controller.dispose);
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording', sessionId: 'a'));
      await controller.drainRuntimeEvents();
      expect(controller.activeSessionId, 'a');

      // The store may no longer be readable. Only in-memory fields remain.
      bridge.emit(
        CaptureSnapshot.fromMap({
          'state': 'completed_with_gaps',
          'sessionId': 'a',
          'directory': '/tmp/a',
          'error': 'Storage error',
        }),
      );
      await controller.drainRuntimeEvents();
      expect(provider.endCount, 1);
      expect(controller.hasActiveWork, isFalse);

      bridge.emit(_snapshot(state: 'recording', sessionId: 'b'));
      await controller.drainRuntimeEvents();
      expect(controller.activeSessionId, 'b');
      expect(controller.activeDirectory, '/tmp/b');
    },
  );

  test(
    'controlled terminal state ends ASR without session_stopped event',
    () async {
      final bridge = _ControllerBridge();
      final provider = _ControllerProvider();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
      );
      await controller.initialize();

      bridge.emit(_snapshot(state: 'recording'));
      bridge.emit(_snapshot(state: 'recording', chunk: _chunk(0)));
      bridge.emit(
        _snapshot(
          state: 'completed_with_gaps',
          event: 'storage_pressure_controlled_stop',
        ),
      );
      await controller.drainRuntimeEvents();

      expect(provider.endCount, 1);
      expect(controller.activeSessionId, isNull);
      expect(controller.error, isNull);

      controller.dispose();
      await bridge.close();
    },
  );

  test(
    'worker replacement catch-up starts at the final drained high-water',
    () async {
      final bridge = _ControllerBridge();
      final provider = _ResilientControllerProvider();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
        enableFaultInjection: true,
      );
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording'));
      await controller.drainRuntimeEvents();

      await controller.injectWorkerCrashForTest();
      bridge.emit(_snapshot(state: 'completed', event: 'session_stopped'));
      await controller.drainRuntimeEvents();

      expect(bridge.requestedAfterSample, 16000);
      expect(provider.catchUpChunkIndexes, [1, 2]);

      controller.dispose();
      await bridge.close();
    },
  );

  test(
    'profile resilience controls invoke the real-provider contract and audit',
    () async {
      final bridge = _ControllerBridge();
      final provider = _ResilientControllerProvider();
      final controller = Stage1TranscriptionController(
        bridge: bridge,
        provider: provider,
        enableFaultInjection: true,
      );
      await controller.initialize();
      bridge.emit(_snapshot(state: 'recording'));
      await controller.drainRuntimeEvents();

      expect(controller.faultControlsAvailable, isTrue);
      expect(controller.canInjectFault, isTrue);

      await controller.injectWorkerCrashForTest();
      await controller.injectMissingModelForTest();
      expect(controller.modelFaultActive, isTrue);
      await controller.restoreModelForTest();
      await controller.toggleForcedOverflowForTest();
      expect(controller.forcedProcessingDelayMs, 2500);
      await controller.toggleForcedOverflowForTest();
      await controller.drainDiagnosticEvents();

      expect(provider.workerCrashCount, 1);
      expect(provider.missingModelCount, 1);
      expect(provider.restoreModelCount, 1);
      expect(provider.delayChanges, [2500, 0]);
      expect(
        bridge.persistedEventTypes,
        containsAll([
          'asr_worker_crash_injected',
          'asr_worker_native_resources_released',
          'asr_worker_crashed',
          'asr_worker_restarted',
          'asr_model_missing_injected',
          'asr_model_unavailable',
          'asr_model_restored',
          'asr_processing_delay_changed',
        ]),
      );

      controller.dispose();
      await bridge.close();
    },
  );
}

TimelineItem _cloudSentence(String id) => TimelineItem.fromMap({
  'kind': 'transcript',
  'segmentId': 'segment_$id',
  'source': 'bailian',
  'isFinal': true,
  'sampleOffset': 0,
  'endSample': 16000,
  'text': 'source-$id',
});

CaptureSnapshot _snapshot({
  required String state,
  String sessionId = 'session_stage1',
  String? event,
  CommittedAudioChunk? chunk,
  bool cloud = false,
  bool recordingOnly = false,
  int? stoppedAt,
  int? localFrom,
}) => CaptureSnapshot(
  bailianRealtime: cloud,
  recordingOnly: recordingOnly,
  cloudStoppedAtSample: stoppedAt ?? localFrom,
  localFromSample: localFrom,
  state: state,
  capturedMs: chunk?.endSample == null ? 0 : chunk!.endSample ~/ 16,
  committedMs: chunk?.endSample == null ? 0 : chunk!.endSample ~/ 16,
  rpoMs: 0,
  chunkCount: chunk == null ? 0 : chunk.index + 1,
  asrMode: 'normal',
  asrQueueDepth: 0,
  asrDroppedBuffers: 0,
  asrDroppedSamples: 0,
  asrFailedSamples: 0,
  directory: '/tmp/$sessionId',
  sessionId: sessionId,
  event: event,
  committedChunk: chunk,
);

CommittedAudioChunk _chunk(
  int index, [
  String directory = '/tmp/session_stage1',
]) => CommittedAudioChunk(
  sessionId: directory.split('/').last,
  directory: directory,
  index: index,
  path: '$directory/audio/chunk_$index.pcm',
  startSample: index * 16000,
  endSample: (index + 1) * 16000,
  sampleRate: 16000,
);

class _UnavailableRealtimeFiles extends Fake
    implements LocalModelRuntimeResolver {
  int reads = 0;
  @override
  Future<RealtimeModelFiles> activeRealtimeModelFiles() async {
    reads++;
    throw StateError('selected model not installed');
  }
}

class _UnusedMedia extends Fake implements SessionMediaPort {}

class _ControllerBridge implements TranscriptionRuntime {
  final _events = StreamController<CaptureSnapshot>.broadcast(sync: true);
  int? requestedAfterSample;
  final requestedAfterSamples = <int>[];
  final persistedEventTypes = <String>[];
  bool failGapCommit = false;
  int? testAudioSamples;
  final timelineItems = <TimelineItem>[];
  var timelineFailuresRemaining = 0;
  int? failCommitOnceAt;
  final writeAttempts = <int>[];
  Completer<List<TimelineItem>>? nextRead;
  var timelineCallCount = 0;

  void emit(CaptureSnapshot snapshot) => _events.add(snapshot);

  Future<void> close() => _events.close();

  @override
  Stream<CaptureSnapshot> get events => _events.stream;

  @override
  Future<List<CommittedAudioChunk>> committedChunks(
    String directory, {
    int afterSample = 0,
  }) async {
    requestedAfterSample = afterSample;
    requestedAfterSamples.add(afterSample);
    if (testAudioSamples case final samples?) {
      return [
        CommittedAudioChunk(
          sessionId: directory.split('/').last,
          directory: directory,
          index: 0,
          path: '$directory/audio/test.pcm',
          startSample: 0,
          endSample: samples,
          sampleRate: 16000,
        ),
      ];
    }
    return [
      _chunk(1, directory),
      _chunk(2, directory),
    ].where((chunk) => chunk.endSample > afterSample).toList(growable: false);
  }

  @override
  Future<void> commitTranscriptSegment(TranscriptSegment segment) async {
    writeAttempts.add(segment.startSample);
    if (failCommitOnceAt == segment.startSample) {
      failCommitOnceAt = null;
      await Future<void>.delayed(Duration.zero);
      throw StateError('Simulated write failure');
    }
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'transcript',
        'eventId': segment.segmentId,
        'sampleOffset': segment.startSample,
        'endSample': segment.endSample,
        'startMs': segment.startMs,
        'endMs': segment.endMs,
        'text': segment.text,
      }),
    );
  }

  @override
  Future<void> commitStage1Event(
    String directory, {
    required String type,
    required int sampleOffset,
    Map<String, Object?> payload = const {},
  }) async {
    if (failGapCommit && type == 'bailian_transcription_gap_filled') {
      throw StateError('write failed');
    }
    persistedEventTypes.add(type);
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'event',
        'eventId': 'event_${timelineItems.length}',
        'type': type,
        'sampleOffset': sampleOffset,
        'atMs': sampleOffset ~/ 16,
        'payload': payload,
      }),
    );
  }

  @override
  Future<List<TimelineItem>> timeline(String directory) async {
    timelineCallCount += 1;
    final delayed = nextRead;
    nextRead = null;
    if (delayed != null) return delayed.future;
    if (timelineFailuresRemaining > 0) {
      timelineFailuresRemaining -= 1;
      throw StateError('Database is locked');
    }
    return List<TimelineItem>.unmodifiable(timelineItems);
  }
}

class _ControllerProvider implements TranscriptionProvider {
  _ControllerProvider({
    this.emitCatchUpSegment = false,
    this.pauseInitialization = false,
  });

  final bool emitCatchUpSegment;
  final bool pauseInitialization;
  final _partials = StreamController<TranscriptPartial>.broadcast();
  final _segments = StreamController<TranscriptSegment>.broadcast();
  final _states = StreamController<TranscriptionWorkerState>.broadcast();
  final liveChunkIndexes = <int>[];
  final liveStarts = <int>[];
  final catchUpChunkIndexes = <int>[];
  final catchUpChunks = <CommittedAudioChunk>[];
  final _initializationGate = Completer<void>();
  TranscriptionSessionContext? _context;
  var initializeCount = 0;
  var startCount = 0;
  var endCount = 0;

  @override
  Stream<TranscriptPartial> get partials => _partials.stream;

  @override
  Stream<TranscriptSegment> get segments => _segments.stream;

  @override
  Stream<TranscriptionWorkerState> get states => _states.stream;

  @override
  Future<void> initialize() async {
    initializeCount += 1;
    if (pauseInitialization) await _initializationGate.future;
    _states.add(
      const TranscriptionWorkerState(status: TranscriptionWorkerStatus.ready),
    );
  }

  @override
  Future<void> startSession(TranscriptionSessionContext context) async {
    startCount += 1;
    _context = context;
  }

  @override
  EnqueueResult tryEnqueue(CommittedAudioChunk chunk) {
    liveChunkIndexes.add(chunk.index);
    liveStarts.add(chunk.startSample);
    return chunk.index == 1 ? EnqueueResult.queueFull : EnqueueResult.accepted;
  }

  @override
  Future<void> transcribeCommittedChunks(
    List<CommittedAudioChunk> chunks,
  ) async {
    catchUpChunkIndexes.addAll(chunks.map((chunk) => chunk.index));
    catchUpChunks.addAll(chunks);
    final context = _context;
    if (emitCatchUpSegment && chunks.isNotEmpty && context != null) {
      _segments.add(
        TranscriptSegment(
          segmentId:
              '${context.sessionId}_seg_${chunks.first.startSample}_${chunks.last.endSample}',
          sessionId: context.sessionId,
          directory: context.directory,
          startSample: chunks.first.startSample,
          endSample: chunks.last.endSample,
          text: '恢复后的尾段',
          rawText: '恢复后的尾段',
          language: 'zh',
          source: 'sherpa_onnx',
          modelId: 'test-model',
          isFinal: true,
        ),
      );
    }
  }

  @override
  Future<void> endSession() async {
    endCount += 1;
    _context = null;
  }

  void completeInitialization() {
    if (!_initializationGate.isCompleted) _initializationGate.complete();
  }

  @override
  Future<void> dispose() async {
    await _partials.close();
    await _segments.close();
    await _states.close();
  }
}

class _RecoveryAwareControllerProvider extends _ControllerProvider
    implements TranscriptionRecoveryReconciliation {
  var reconcileCount = 0;
  var reconciledHighWater = -1;
  var reconciledFinalSegmentCount = -1;

  @override
  Future<void> completeRecoveredSession({
    required TranscriptionSessionContext context,
    required int completedHighWater,
    required int finalSegmentCount,
  }) async {
    reconcileCount += 1;
    reconciledHighWater = completedHighWater;
    reconciledFinalSegmentCount = finalSegmentCount;
  }
}

class _ResilientControllerProvider extends _ControllerProvider
    implements TranscriptionResilienceControl {
  final _diagnostics = StreamController<TranscriptionDiagnosticEvent>.broadcast(
    sync: true,
  );
  var workerCrashCount = 0;
  var missingModelCount = 0;
  var restoreModelCount = 0;
  final delayChanges = <int>[];
  var _delayMs = 0;
  var _modelFault = false;

  @override
  Stream<TranscriptionDiagnosticEvent> get diagnosticEvents =>
      _diagnostics.stream;

  @override
  int get forcedProcessingDelayMs => _delayMs;

  @override
  bool get modelFaultActive => _modelFault;

  @override
  int get lastTranscribedSample => 16000;

  @override
  Future<void> terminateWorkerForTest() async {
    workerCrashCount += 1;
    _emit('asr_worker_crash_injected');
    _states.add(
      const TranscriptionWorkerState(
        status: TranscriptionWorkerStatus.catchUpRequired,
        lastTranscribedSample: 8000,
      ),
    );
    _emit('asr_worker_native_resources_released');
    _states.add(
      const TranscriptionWorkerState(
        status: TranscriptionWorkerStatus.catchUpRequired,
        lastTranscribedSample: 16000,
      ),
    );
    _emit('asr_worker_crashed');
    _emit('asr_worker_restarted');
  }

  @override
  Future<void> restartWithMissingModelForTest() async {
    missingModelCount += 1;
    _modelFault = true;
    _emit('asr_model_missing_injected');
    _emit('asr_worker_native_resources_released');
    _states.add(
      const TranscriptionWorkerState(
        status: TranscriptionWorkerStatus.failed,
        lastTranscribedSample: 16000,
      ),
    );
    _emit('asr_model_unavailable');
  }

  @override
  Future<void> restoreModelForTest() async {
    restoreModelCount += 1;
    _modelFault = false;
    _emit('asr_model_restored');
    _emit('asr_worker_restarted');
  }

  @override
  Future<void> setProcessingDelayForTest(int delayMs) async {
    _delayMs = delayMs;
    delayChanges.add(delayMs);
    _emit('asr_processing_delay_changed');
  }

  void _emit(String type) {
    _diagnostics.add(
      TranscriptionDiagnosticEvent(type: type, sampleOffset: 16000),
    );
  }

  @override
  Future<void> dispose() async {
    await _diagnostics.close();
    await super.dispose();
  }
}

class _SlowRefinement implements FullTextRefinementService {
  RefinedFullTextDocument? nextResult;
  final first = Completer<RefinedFullTextDocument>();
  final requests = <FullTextRefinementRequest>[];
  @override
  Future<RefinedFullTextDocument> refine(FullTextRefinementRequest request) {
    requests.add(request);
    if (requests.length == 1) return first.future;
    return Future.value(
      nextResult ??
          RefinedFullTextDocument.fromMap({'sessionId': request.sessionId}),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MultiSegmentRecovery extends _ControllerProvider {
  @override
  Future<void> transcribeCommittedChunks(
    List<CommittedAudioChunk> chunks,
  ) async {
    final context = _context!;
    for (
      var start = chunks.first.startSample;
      start < chunks.last.endSample;
      start += 8000
    ) {
      _segments.add(
        TranscriptSegment(
          segmentId: 'recovery_$start',
          sessionId: context.sessionId,
          directory: context.directory,
          startSample: start,
          endSample: start + 8000,
          text: 'segment $start',
          rawText: 'segment $start',
          language: 'en',
          source: 'sherpa_onnx',
          modelId: 'test-model',
          isFinal: true,
        ),
      );
    }
  }
}
