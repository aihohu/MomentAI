import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/core/asr/gap_repair.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/timeline/transcription_gap.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/product/canonical_session_text.dart';
import 'package:momentai/product/full_text_search.dart';
import 'package:momentai/product/timeline_display_item.dart';
import 'package:momentai/product/timeline_turn.dart';

TimelineItem marker(int start, int end, {List<Map>? result}) =>
    TimelineItem.fromMap({
      'kind': 'event',
      'type': result == null ? cloudGapEventType : filledGapEventType,
      'sampleOffset': start,
      'payload': {
        'fromSample': start,
        'toSample': end,
        if (result != null) ...{'modelId': 'sensevoice', 'segments': result},
      },
    });

Map<String, Object> part(int start, int end, String text) => {
  'startSample': start,
  'endSample': end,
  'text': text,
};

TimelineItem finalRow(int start, int end, String text) => TimelineItem.fromMap({
  ...part(start, end, text),
  'kind': 'transcript',
  'segmentId': 'cloud-$start',
  'sampleOffset': start,
});

void main() {
  test('only pending short gaps in the cloud interval are eligible', () {
    const second = 16000;
    final short = marker(0, second);
    final thirty = marker(second, 31 * second);
    final longer = marker(31 * second, 61 * second + 1);
    expect(automaticGapRepairs([thirty, short, short, longer]), [
      (start: 0, end: second),
      (start: second, end: 31 * second),
    ]);
    expect(automaticGapRepairs([short, thirty], cloudEnd: second), [
      (start: 0, end: second),
    ]);
    expect(
      automaticGapRepairs([
        short,
        marker(0, second, result: [part(0, second, '已补')]),
      ]),
      isEmpty,
    );
    final limit = [
      for (var i = 0; i < 4; i++)
        marker(i * 30 * second, (i + 1) * 30 * second),
    ];
    expect(automaticGapRepairs(limit), hasLength(4));
    expect(
      automaticGapRepairs([...limit, marker(120 * second, 120 * second + 1)]),
      isEmpty,
    );
  });

  test('only known final cloud sentences without gaps stand on their own', () {
    TimelineItem sentence({String? source, bool? isFinal}) =>
        TimelineItem.fromMap({
          'kind': 'transcript',
          'text': '访谈开始。',
          'source': ?source,
          'isFinal': ?isFinal,
        });
    final cloud = sentence(source: 'bailian', isFinal: true);
    expect(hasCompleteCloudTranscript([cloud]), isTrue);
    expect(
      hasCompleteCloudTranscript([
        cloud,
        marker(100, 200),
        marker(100, 200, result: [part(100, 200, '补齐')]),
      ]),
      isTrue,
    );
    expect(
      hasCompleteCloudTranscript([
        marker(0, 16000),
        marker(0, 16000, result: [part(0, 16000, '唯一一句')]),
      ]),
      isTrue,
    );
    for (final items in <List<TimelineItem>>[
      [],
      [marker(0, 16000)],
      [
        marker(0, 16000, result: [part(0, 16000, '孤立结果')]),
      ],
      [cloud, sentence(source: 'bailian', isFinal: false)],
      [cloud, sentence(source: 'sherpa_onnx', isFinal: true)],
      [cloud, sentence()],
      [cloud, marker(100, 200)],
    ]) {
      expect(hasCompleteCloudTranscript(items), isFalse);
    }
  });
  test(
    'completion matches exactly one original range, rejects malformed and orphan results',
    () {
      final gap = marker(10, 100),
          longer = marker(10, 101),
          malformed = marker(12, 12);
      final timeline = [
        gap,
        longer,
        malformed,
        marker(10, 100, result: [part(9, 90, 'out of bounds')]),
        marker(11, 30, result: [part(11, 30, 'orphan')]),
      ];
      expect(pendingTranscriptionGaps(timeline), [gap, longer]);
      final filled = marker(10, 100, result: [part(15, 80, 'recovered')]);
      final index = TranscriptionGapIndex([...timeline, filled, gap, filled]);
      expect(index.pending, [longer]);
      expect(index.fills.values.single.single.playbackId, 'gap-10-100-15');
    },
  );

  test(
    'target ranges skip confirmed live text and a prior overlapping repair',
    () {
      final rows = [
        finalRow(0, 15, 'first'),
        marker(20, 30),
        marker(20, 30, result: [part(20, 30, 'second')]),
        finalRow(70, 110, 'end'),
      ];
      expect(
        TranscriptionGapIndex(rows).uncovered((start: 10, end: 100), rows),
        [(start: 15, end: 20), (start: 30, end: 70)],
      );
    },
  );

  test(
    'gap text reaches timeline, full text, search and canonical AI source without changing a live ID',
    () {
      final raw = [
        finalRow(0, 10, 'before'),
        marker(10, 60),
        marker(10, 60, result: [part(15, 55, 'inside')]),
        finalRow(60, 100, 'after'),
        marker(100, 180),
      ];
      const none = FullTextRefinementSnapshot.unavailable();
      final projection = projectTimelineForDisplay(
        timeline: raw,
        refinement: none,
        preference: TimelineTextPreference.live,
      );
      expect(projection.items.map((i) => i.source.type), [
        'transcript',
        gapTranscriptType,
        'transcript',
        cloudGapEventType,
      ]);
      expect(groupTimelineTurns(projection.items).length, 4);
      final result = projectFullTextForSearch(
        sessionId: 's',
        timeline: raw,
        refinement: none,
      );
      expect(result.text, 'before\n\ninside\n\nafter');
      expect(result.search('inside').single.playbackItem?.sampleOffset, 15);
      expect(
        canonicalSessionText(timeline: raw, refinement: none).fullText,
        result.text,
      );

      // Existing continuous text may contain additional words without live anchors.
      expect(
        continuousTextWithGapFills(
          'intro before\n\nafter outro',
          projection.items,
        ),
        'intro before\n\ninside\n\nafter outro',
      );
      expect(
        continuousTextWithGapFills(
          'before inside after outro',
          projection.items,
        ),
        'before inside after outro',
      );
      expect(
        sourceTimelineFingerprint(refinementTimelineSources(raw)),
        sourceTimelineFingerprint(
          refinementTimelineSources([raw.first, raw[3]]),
        ),
      );
    },
  );
}
