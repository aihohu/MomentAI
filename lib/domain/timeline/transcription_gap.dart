import 'timeline_item.dart';

const cloudGapEventType = 'bailian_transcription_gap';
const filledGapEventType = 'bailian_transcription_gap_filled';
const gapTranscriptType = 'gapTranscript';

/// Silent intervals need no transcript. Only recorded provenance and gap
/// events determine whether the final cloud text can stand on its own.
bool hasCompleteCloudTranscript(Iterable<TimelineItem> timeline) {
  var hasText = false;
  var hasGap = false;
  for (final item in timeline) {
    if (item.type == cloudGapEventType) {
      if (transcriptionGapRange(item) == null) return false;
      hasGap = true;
    }
    if (!item.isTranscript) continue;
    if (!item.isBailianFinal || item.text.trim().isEmpty) return false;
    hasText = true;
  }
  if (!hasGap) return hasText;
  // A short capture may have lost the only cloud sentence. Valid local
  // supplements can then be the recording's entire readable transcript.
  final index = TranscriptionGapIndex(timeline);
  return index.fills.isNotEmpty && index.pending.isEmpty;
}

typedef GapRange = ({int start, int end});

GapRange? transcriptionGapRange(TimelineItem item) {
  final start = item.payload['fromSample'];
  final end = item.payload['toSample'];
  if (start is! int ||
      end is! int ||
      start < 0 ||
      end <= start ||
      item.sampleOffset != start) {
    return null;
  }
  return (start: start, end: end);
}

/// One event commits a whole result. A duplicate or partial/malformed event
/// cannot suppress a different gap or expose unanchored text to a reader.
class TranscriptionGapIndex {
  TranscriptionGapIndex(Iterable<TimelineItem> timeline) {
    for (final item in timeline) {
      if (item.type != cloudGapEventType) continue;
      final range = transcriptionGapRange(item);
      if (range != null) originals.putIfAbsent(range, () => item);
    }
    if (originals.isEmpty) return;
    for (final item in timeline) {
      if (item.type != filledGapEventType) continue;
      final range = transcriptionGapRange(item);
      final model = item.payload['modelId'];
      if (range == null ||
          !originals.containsKey(range) ||
          fills.containsKey(range) ||
          model is! String ||
          model.trim().isEmpty) {
        continue;
      }
      final rows = item.payload['segments'];
      if (rows is! List || rows.isEmpty) continue;
      final segments = <TimelineItem>[];
      var cursor = range.start;
      for (final row in rows) {
        if (row is! Map) break;
        final start = row['startSample'],
            end = row['endSample'],
            text = row['text'];
        if (start is! int ||
            end is! int ||
            start < cursor ||
            end <= start ||
            end > range.end ||
            text is! String ||
            text.trim().isEmpty) {
          break;
        }
        segments.add(
          TimelineItem.fromMap({
            'kind': 'transcript',
            'type': gapTranscriptType,
            'segmentId': 'gap-${range.start}-${range.end}-$start',
            'sampleOffset': start,
            'endSample': end,
            'endMs': end ~/ 16,
            'text': text,
            'payload': {'modelId': model},
          }),
        );
        cursor = end;
      }
      if (segments.length == rows.length) fills[range] = segments;
    }
  }

  final originals = <GapRange, TimelineItem>{};
  final fills = <GapRange, List<TimelineItem>>{};

  Iterable<TimelineItem> get pending => originals.entries
      .where((entry) => !fills.containsKey(entry.key))
      .map((entry) => entry.value);

  /// Exclude portions for which a final cloud or prior local result exists.
  List<GapRange> uncovered(GapRange gap, Iterable<TimelineItem> timeline) {
    final covered = [
      for (final item in [
        ...timeline,
        ...fills.values.expand((items) => items),
      ])
        if (item.isTranscript &&
            item.text.trim().isNotEmpty &&
            item.endSample > item.sampleOffset &&
            item.sampleOffset < gap.end &&
            item.endSample > gap.start)
          (start: item.sampleOffset, end: item.endSample),
    ]..sort((a, b) => a.start.compareTo(b.start));
    final ranges = <GapRange>[];
    var cursor = gap.start;
    for (final segment in covered) {
      if (segment.start > cursor) {
        ranges.add((start: cursor, end: segment.start));
      }
      if (segment.end > cursor) cursor = segment.end;
    }
    if (cursor < gap.end) ranges.add((start: cursor, end: gap.end));
    return ranges;
  }
}

List<TimelineItem> pendingTranscriptionGaps(Iterable<TimelineItem> timeline) =>
    TranscriptionGapIndex(timeline).pending.toList(growable: false);
