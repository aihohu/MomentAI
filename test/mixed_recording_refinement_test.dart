import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/domain/audio/committed_audio_chunk.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/timeline/transcription_gap.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/canonical_session_text.dart';
import 'package:momentai/product/full_text_search.dart';
import 'package:momentai/product/local_search.dart';
import 'package:momentai/product/session_ai_source.dart';
import 'package:momentai/product/timeline_display_item.dart';

class _Reader extends Fake implements SessionExperienceGateway {
  _Reader(this.rows, this.snapshot);
  final List<TimelineItem> rows;
  final FullTextRefinementSnapshot snapshot;
  @override
  Future<List<TimelineItem>> timeline(String directory) async => rows;
  @override
  Future<FullTextRefinementSnapshot> fullTextRefinement(
    String directory,
  ) async => snapshot;
}

final _session = SessionSummary.fromMap({
  'sessionId': 'mixed',
  'title': 'Session',
  'state': 'completed',
  'durationSamples': 96000,
  'durationMs': 6000,
});

TimelineItem _caption(int start, int end, String text, {bool cloud = true}) =>
    TimelineItem.fromMap({
      'kind': 'transcript',
      'segmentId': 's$start',
      'source': cloud ? 'bailian' : 'sherpa_onnx',
      'isFinal': true,
      'sampleOffset': start,
      'endSample': end,
      'text': text,
    });

TimelineItem _gap(int start, int end, {String? fill}) => TimelineItem.fromMap({
  'type': fill == null ? cloudGapEventType : filledGapEventType,
  'sampleOffset': start,
  'payload': {
    'fromSample': start,
    'toSample': end,
    if (fill != null) ...{
      'modelId': 'sensevoice',
      'segments': [
        {'startSample': start, 'endSample': end, 'text': fill},
      ],
    },
  },
});

FullTextRefinementRequest _request(
  List<TimelineItem> timeline, {
  int? boundary,
  PostTranscriptionRun? run,
}) => FullTextRefinementRequest(
  sessionId: 'mixed',
  directory: 'synthetic',
  localFromSample: boundary,
  timeline: timeline,
  run: run,
  chunks: [
    CommittedAudioChunk(
      sessionId: 'mixed',
      directory: 'synthetic',
      path: 'synthetic/audio.pcm',
      index: 0,
      startSample: 0,
      endSample: 96000,
      sampleRate: 16000,
    ),
  ],
);

RefinedFullTextSegment _segment(int start, int end, String text) =>
    RefinedFullTextSegment(
      startSample: start,
      endSample: end,
      text: text,
      language: 'zh',
      emotion: '',
      event: '',
    );

Matcher _issue(PostTranscriptionIssue expected) => throwsA(
  isA<PostTranscriptionError>().having((e) => e.issue, 'issue', expected),
);

void main() {
  test(
    'automatic windows never cross the cloud end, explicit retranscription still reads all audio',
    () {
      final timeline = [
        _caption(0, 33000, 'latched cloud final'),
        _caption(34000, 38000, 'local caption', cloud: false),
      ];
      final request = _request(timeline, boundary: 32000);
      expect(request.automaticLocalStart, 33000);
      final local = request.rangesFor(96000).single;
      expect((local.startSample, local.endSample), (33000, 50800));
      final explicit = _request(
        timeline,
        boundary: 32000,
        run: PostTranscriptionRun(PostLanguage.en),
      );
      expect(explicit.automaticLocalStart, isNull);
      final entire = explicit.rangesFor(96000).single;
      expect((entire.startSample, entire.endSample), (0, 96000));
      for (final boundary in [-1, 96000, 100000]) {
        expect(
          () => _request(timeline, boundary: boundary).rangesFor(96000),
          _issue(PostTranscriptionIssue.incompleteAudio),
        );
      }
    },
  );

  test(
    'preserves repeated cloud wording, ids and one ordered gap fill when composing a mixed recording',
    () {
      final timeline = [
        _caption(0, 16000, 'AI方案。'),
        _gap(16000, 20000),
        _gap(16000, 20000, fill: '补齐。'),
        _caption(20000, 32000, 'AI方案。'),
        _caption(35000, 80000, '本机识别。', cloud: false),
      ];
      final sources = refinementTimelineSources(timeline);
      final projection = projectRefinedTimeline(
        sources: sources,
        localFromSample: 32000,
        canonicalTokens: const [
          RefinedFullTextToken(
            text: '忽略',
            atSample: 31999,
            sourceWindowIndex: 0,
            sourceTokenIndex: 0,
          ),
          RefinedFullTextToken(
            text: '本机精修。',
            atSample: 32001,
            sourceWindowIndex: 0,
            sourceTokenIndex: 1,
          ),
        ],
      );
      expect(projection.map((e) => e.refinedText), ['AI方案。', 'AI方案。', '本机精修。']);
      expect(projection.map((e) => e.fallback), [true, true, false]);
      final full = composeMixedFullText(
        localFromSample: 32000,
        projection: projection,
        segments: [],
      );
      expect(full, 'AI方案。\n\nAI方案。\n\n本机精修。');
      final document = RefinedFullTextDocument.fromMap({
        'localFromSample': 32000,
        'sourceAudioSamples': 96000,
        'fullText': full,
        'composerVersion': refinedTimelineComposerVersion,
        'sourceTimelineFingerprint': sourceTimelineFingerprint(sources),
        'timelineProjection': projection.map((row) => row.toMap()).toList(),
      });
      final text = canonicalSessionText(
        timeline: timeline,
        refinement: FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.ready,
          document: document,
        ),
      );
      expect(text.segments.map((s) => s.segmentId), [
        's0',
        'gap-16000-20000-16000',
        's20000',
        's35000',
      ]);
      expect(text.fullText, 'AI方案。\n\n补齐。\n\nAI方案。\n\n本机精修。');
      expect(text.availability, TimelineDisplayAvailability.ready);
      expect(text.segments.first.textLayer, TimelineTextLayer.live);
      expect(text.segments[1].liveText, isEmpty);
      expect(text.segments[1].refinedText, '补齐。');
      expect(text.segments.last.textLayer, TimelineTextLayer.refined);
    },
  );

  test(
    'a local tail without live captions starts at the switch and keeps the cloud prefix after restart',
    () async {
      final timeline = [_caption(0, 29000, '定稿。')];
      final request = _request(timeline, boundary: 32000);
      final range = request.rangesFor(96000).single;
      expect((range.startSample, range.endSample), (32000, 96000));
      final sources = refinementTimelineSources(timeline);
      final projection = projectRefinedTimeline(
        sources: sources,
        canonicalTokens: [],
        localFromSample: 32000,
      );
      final segments = [_segment(32000, 96000, '本机尾段。')];
      final full = composeMixedFullText(
        localFromSample: 32000,
        projection: projection,
        segments: segments,
      );
      expect(full, '定稿。\n\n本机尾段。');
      final directory = await Directory.systemTemp.createTemp('moment-mixed-');
      addTearDown(() => directory.delete(recursive: true));
      final doc = RefinedFullTextDocument.fromMap({
        'sessionId': 'mixed',
        'sourceAudioSamples': 96000,
        'localFromSample': 32000,
        'fullText': full,
        'sourceTimelineFingerprint': sourceTimelineFingerprint(sources),
        'composerVersion': refinedTimelineComposerVersion,
        'timelineProjection': projection.map((row) => row.toMap()).toList(),
        'segments': segments.map((s) => s.toMap()).toList(),
      });
      await File(
        '${directory.path}/full_text_refinement.json',
      ).writeAsString(jsonEncode(doc.toMap()));
      final snapshot = await SenseVoiceFullTextRefinementService().snapshot(
        directory.path,
      );
      expect(snapshot.document!.localFromSample, 32000);
      expect(snapshot.document!.fullText, full);
      expect(
        canonicalSessionText(timeline: timeline, refinement: snapshot).fullText,
        full,
      );
      final repaired = [
        ...timeline,
        _gap(29000, 32000),
        _gap(29000, 32000, fill: '补齐。'),
      ];
      const combined = '定稿。\n\n补齐。\n\n本机尾段。';
      final speakers = SpeakerDiarizationDocument.fromMap({
        'sessionId': 'mixed',
        'sampleRate': 16000,
        'sourceAudioSamples': 96000,
        'segments': [
          {'speakerId': 'speaker_1', 'startSample': 0, 'endSample': 96000},
        ],
      });
      for (final profile in [null, speakers]) {
        final ai = sessionAiSource(
          session: _session,
          timeline: repaired,
          refinement: snapshot,
          speakers: profile,
        );
        expect(ai.text, combined);
        expect(ai.hasGaps, isFalse);
        expect(ai.textLayer, l10n.sessionTranscriptLabel);
        expect(ai.segments.map((s) => s.startSample), [0, 29000, 32000]);
        if (profile != null) expect(ai.speakerText!['segments'], hasLength(3));
        final search = projectFullTextForSearch(
          sessionId: 'mixed',
          timeline: repaired,
          refinement: snapshot,
          speakers: profile,
        );
        expect(search.text, combined);
        expect(search.search('补齐').single.playbackItem!.sampleOffset, 29000);
        expect(search.search('尾段').single.playbackItem!.sampleOffset, 32000);
      }
      final controller = RecordsSearchController(_Reader(repaired, snapshot));
      addTearDown(controller.dispose);
      await controller.search('尾段', [_session]);
      expect(controller.results.single.contentMatchCount, 1);
      expect(
        controller.results.single.previewHits.single.playbackItem!.playbackId,
        'post-32000-0',
      );
      await controller.search('补齐', [_session]);
      expect(
        controller.results.single.previewHits.single.sourceLabel,
        l10n.gapTranscriptSource,
      );
      final imported = FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument.fromMap({
          ...doc.toMap(),
          'fullText': combined,
        }),
      );
      expect(
        canonicalSessionText(timeline: repaired, refinement: imported).fullText,
        combined,
      );
    },
  );

  test(
    'a repaired cloud gap has stable playback and no synthetic live row',
    () {
      final rows = [
        _caption(0, 16000, '起点'),
        _gap(16000, 32000),
        _gap(16000, 32000, fill: '补充内容'),
      ];
      const empty = FullTextRefinementSnapshot.unavailable();
      final ai = sessionAiSource(
        session: _session,
        timeline: rows,
        refinement: empty,
      );
      expect(ai.text, '起点\n\n补充内容');
      expect(ai.textLayer, l10n.sessionTranscriptLabel);
      expect(ai.hasGaps, isFalse);
      expect(ai.segments.last.startSample, 16000);
      final full = projectFullTextForSearch(
        sessionId: 'mixed',
        timeline: rows,
        refinement: empty,
      );
      expect(full.search('补充').single.sourceLabel, l10n.gapTranscriptSource);
      expect(
        full.search('补充').single.playbackItem!.playbackId,
        ai.segments.last.segmentId,
      );
    },
  );

  test('gap decode skips finals, previous fills and out-of-range padding', () {
    final request = _request(
      [
        _caption(0, 24000, 'before'),
        _gap(16000, 80000),
        _gap(32000, 40000),
        _gap(32000, 40000, fill: 'existing'),
        _caption(64000, 96000, 'after'),
      ],
      boundary: 64000,
      run: PostTranscriptionRun.forGap(PostLanguage.auto, 16000, 80000),
    );
    final ranges = request.rangesFor(96000);
    expect(ranges.map((r) => (r.startSample, r.endSample)), [
      (24000, 32000),
      (40000, 64000),
    ]);
    final left = _segment(24000, 32000, 'one');
    expect(
      composeGapText(
        ranges: ranges,
        segments: [left, _segment(40000, 64000, '二')],
      ),
      'one\n\n二',
    );
    expect(
      () => composeGapText(ranges: ranges, segments: [left]),
      _issue(PostTranscriptionIssue.noGapSpeech),
    );
    expect(
      () => composeGapText(
        ranges: ranges,
        segments: [left, _segment(38000, 64000, 'two')],
      ),
      _issue(PostTranscriptionIssue.gapChanged),
    );
    for (final text in ['', '   ', '。', '...', '☃', '<|nospeech|>。']) {
      expect(
        () => composeGapText(
          ranges: ranges,
          segments: [left, _segment(40000, 64000, text)],
        ),
        _issue(PostTranscriptionIssue.noGapSpeech),
      );
    }
  });
}
