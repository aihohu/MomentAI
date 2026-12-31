import 'package:momentai/l10n/app_localization.dart';
import '../core/asr/full_text_refinement_service.dart';
import '../domain/timeline/timeline_item.dart';
import '../domain/timeline/transcription_gap.dart';
import '../domain/transcript/refined_full_text.dart';

/// Presentation only. Keep every event in storage, search inputs and exports.
/// A pause has no duration in audio samples, so only pair its own end marker.
List<T> readingTimeline<T>(List<T> rows, TimelineItem Function(T) source) {
  final visible = <T>[];
  for (final (i, row) in rows.indexed) {
    final item = source(row);
    if (item.kind == 'event') {
      if (item.isRoutineDeviceEvent ||
          item.type == 'session_started' ||
          item.type == 'session_stopped') {
        continue;
      }
      if (item.type == 'user_pause_began' && i + 1 < rows.length) {
        final next = source(rows[i + 1]);
        final id = item.payload['pause_id'];
        if (next.kind == 'event' &&
            next.type == 'user_pause_ended' &&
            next.sampleOffset == item.sampleOffset &&
            next.payload['end_reason'] == 'resumed' &&
            id is String &&
            id.isNotEmpty &&
            id == next.payload['pause_id']) {
          continue;
        }
      }
    }
    visible.add(row);
  }
  return visible;
}

enum TimelineTextPreference { refined, live }

enum TimelineTextLayer { refined, live, fallback }

enum TimelineDisplayAvailability {
  unavailable,
  processing,
  ready,
  partial,
  failed,
  stale,
}

class TimelineDisplayItem {
  const TimelineDisplayItem({
    required this.source,
    required this.displayText,
    required this.textLayer,
  });

  final TimelineItem source;
  final String displayText;
  final TimelineTextLayer textLayer;
}

class TimelineDisplayProjection {
  const TimelineDisplayProjection({
    required this.items,
    required this.availability,
    required this.fallbackCount,
    required this.canSelectRefined,
    required this.signature,
  });

  final List<TimelineDisplayItem> items;
  final TimelineDisplayAvailability availability;
  final int fallbackCount;
  final bool canSelectRefined;
  final String signature;

  String? statusMessage({
    required TimelineTextPreference preference,
    bool refinementMayBeFinishing = false,
  }) {
    if (refinementMayBeFinishing &&
        (availability == TimelineDisplayAvailability.unavailable ||
            availability == TimelineDisplayAvailability.processing)) {
      return l10n.refiningTextOnThisDeviceShowingThe;
    }
    if (canSelectRefined && preference == TimelineTextPreference.live) {
      return l10n.originalTranscriptGeneratedDuringRecording;
    }
    return switch (availability) {
      TimelineDisplayAvailability.ready =>
        l10n.sensevoiceLocalRefinementOriginalTimingAndAudio,
      TimelineDisplayAvailability.partial =>
        l10n.sensevoiceLocalRefinementSegmentsUseTheLive(
          (fallbackCount).toString(),
        ),
      TimelineDisplayAvailability.processing =>
        l10n.refiningTextOnThisDeviceShowingThe,
      TimelineDisplayAvailability.failed =>
        l10n.refinementIsNotCompleteShowingTheLive,
      TimelineDisplayAvailability.stale =>
        l10n.theTimelineChangedOrTheRefinementVersion,
      TimelineDisplayAvailability.unavailable => null,
    };
  }
}

TimelineDisplayProjection projectTimelineForDisplay({
  required List<TimelineItem> timeline,
  required FullTextRefinementSnapshot refinement,
  required TimelineTextPreference preference,
  bool includePostSegments = false,
}) {
  final base = _projectBaseTimeline(
    timeline.any((item) => item.isRoutineDeviceEvent)
        ? timeline.where((item) => !item.isRoutineDeviceEvent).toList()
        : timeline,
    refinement,
    preference,
    includePostSegments,
  );
  if (!timeline.any((item) => item.type == filledGapEventType)) return base;
  final index = TranscriptionGapIndex(timeline);
  final fills = index.fills.values.expand((rows) => rows).toList()
    ..sort((a, b) => a.sampleOffset.compareTo(b.sampleOffset));
  final items = <TimelineDisplayItem>[];
  int next = 0;
  void addFillsBefore(int? offset) {
    while (next < fills.length &&
        (offset == null || fills[next].sampleOffset < offset)) {
      final row = fills[next++];
      items.add(
        TimelineDisplayItem(
          source: row,
          displayText: row.text,
          textLayer: TimelineTextLayer.refined,
        ),
      );
    }
  }

  for (final entry in base.items) {
    final row = entry.source;
    addFillsBefore(row.sampleOffset);
    if (row.type == filledGapEventType ||
        (row.type == cloudGapEventType &&
            index.fills.containsKey(transcriptionGapRange(row)))) {
      continue;
    }
    items.add(entry);
  }
  addFillsBefore(null);
  return TimelineDisplayProjection(
    items: items,
    availability: base.availability,
    fallbackCount: base.fallbackCount,
    canSelectRefined: base.canSelectRefined,
    signature: '${base.signature}|fills:${index.fills.keys.join(",")}',
  );
}

TimelineDisplayProjection _projectBaseTimeline(
  List<TimelineItem> timeline,
  FullTextRefinementSnapshot refinement,
  TimelineTextPreference preference,
  bool includePostSegments,
) {
  final document = refinement.document;
  final baseSignature = <Object?>[
    refinement.status.name,
    document?.composerVersion,
    document?.sourceTimelineFingerprint,
    document?.createdAt.toUtc().toIso8601String(),
  ].join('|');

  if (document == null) {
    final availability = switch (refinement.status) {
      FullTextRefinementStatus.processing =>
        TimelineDisplayAvailability.processing,
      FullTextRefinementStatus.failed => TimelineDisplayAvailability.failed,
      FullTextRefinementStatus.ready || FullTextRefinementStatus.unavailable =>
        TimelineDisplayAvailability.unavailable,
    };
    return _liveProjection(
      timeline,
      availability: availability,
      signature: baseSignature,
    );
  }

  final sources = refinementTimelineSources(timeline);
  final fingerprint = sourceTimelineFingerprint(sources);
  final localFrom = document.localFromSample;
  if (document.composerVersion != refinedTimelineComposerVersion ||
      (localFrom != null &&
          (localFrom < 0 || localFrom >= document.sourceAudioSamples)) ||
      document.sourceTimelineFingerprint != fingerprint) {
    return _liveProjection(
      timeline,
      availability: TimelineDisplayAvailability.stale,
      signature: '$baseSignature|$fingerprint|stale',
    );
  }

  final sourceById = <String, RefinementTimelineSource>{
    for (final source in sources) source.segmentId: source,
  };
  final projectionById = <String, RefinedTimelineSegment>{};
  for (final segment in document.timelineProjection) {
    final source = sourceById[segment.segmentId];
    if (source == null ||
        source.startSample != segment.startSample ||
        source.endSample != segment.endSample ||
        projectionById.containsKey(segment.segmentId)) {
      return _liveProjection(
        timeline,
        availability: TimelineDisplayAvailability.stale,
        signature: '$baseSignature|$fingerprint|invalid-projection',
      );
    }
    projectionById[segment.segmentId] = segment;
  }

  var fallbackCount = 0;
  var refinedCount = 0;
  final items = timeline
      .map((item) {
        if (!item.isTranscript ||
            (localFrom != null && item.sampleOffset < localFrom)) {
          return TimelineDisplayItem(
            source: item,
            displayText: item.text,
            textLayer: TimelineTextLayer.live,
          );
        }
        final segment = projectionById[item.eventId];
        final hasRefinedText =
            segment != null &&
            !segment.fallback &&
            segment.refinedText.trim().isNotEmpty;
        if (!hasRefinedText) fallbackCount += 1;
        if (hasRefinedText) refinedCount += 1;
        if (preference == TimelineTextPreference.refined && hasRefinedText) {
          return TimelineDisplayItem(
            source: item,
            displayText: segment.refinedText,
            textLayer: TimelineTextLayer.refined,
          );
        }
        return TimelineDisplayItem(
          source: item,
          displayText: item.text,
          textLayer: preference == TimelineTextPreference.refined
              ? TimelineTextLayer.fallback
              : TimelineTextLayer.live,
        );
      })
      .toList(growable: false);

  // An imported file or a switched local tail may have no live captions.
  // Only that part needs the decoder windows as reading/playback anchors.
  final showWindows =
      includePostSegments &&
      document.segments.isNotEmpty &&
      !sources.any((s) => s.startSample >= (localFrom ?? 0));
  final displayed = showWindows
      ? [
          ...items,
          for (final (index, segment) in document.segments.indexed)
            if (segment.startSample >= (localFrom ?? 0) &&
                segment.endSample > segment.startSample &&
                segment.endSample <= document.sourceAudioSamples &&
                segment.text.trim().isNotEmpty)
              TimelineDisplayItem(
                source: TimelineItem.fromMap({
                  'kind': 'transcript',
                  'type': 'postTranscript',
                  'segmentId': 'post-${segment.startSample}-$index',
                  'sampleOffset': segment.startSample,
                  'endSample': segment.endSample,
                  'endMs': segment.endSample ~/ 16,
                  'text': segment.text,
                }),
                displayText: segment.text,
                textLayer: TimelineTextLayer.refined,
              ),
        ]
      : items;
  if (showWindows) {
    displayed.sort(
      (a, b) => a.source.sampleOffset.compareTo(b.source.sampleOffset),
    );
  }
  final availability = fallbackCount == 0
      ? TimelineDisplayAvailability.ready
      : TimelineDisplayAvailability.partial;
  return TimelineDisplayProjection(
    items: displayed,
    availability: availability,
    fallbackCount: fallbackCount,
    canSelectRefined: refinedCount > 0,
    signature:
        '$baseSignature|$fingerprint|${document.timelineProjection.length}|'
        '$fallbackCount',
  );
}

TimelineDisplayProjection _liveProjection(
  List<TimelineItem> timeline, {
  required TimelineDisplayAvailability availability,
  required String signature,
}) => TimelineDisplayProjection(
  items: timeline
      .map(
        (item) => TimelineDisplayItem(
          source: item,
          displayText: item.text,
          textLayer: TimelineTextLayer.live,
        ),
      )
      .toList(growable: false),
  availability: availability,
  fallbackCount: 0,
  canSelectRefined: false,
  signature: signature,
);

/// Keep the saved continuous text byte-for-byte, inserting a local supplement
/// before the next verifiable caption. If that caption was rewritten and its
/// position cannot be established, place the supplement after the saved text.
String continuousTextWithGapFills(
  String original,
  List<TimelineDisplayItem> rows,
) {
  if (!rows.any((row) => row.source.type == gapTranscriptType)) return original;
  // If the paragraphs map exactly to timed rows, their IDs settle even
  // repeated phrases unambiguously. Imports can already contain the fills.
  final captions = rows.where((row) => row.source.isTranscript);
  final withFills = captions.map((row) => row.displayText).join('\n\n');
  if (original == withFills) return original;
  final withoutFills = captions
      .where((row) => row.source.type != gapTranscriptType)
      .map((row) => row.displayText)
      .join('\n\n');
  if (original == withoutFills) return withFills;
  final addAt = <int, List<String>>{};
  final pending = <String>[];
  var cursor = 0;
  void insertBefore(int offset) {
    if (pending.isEmpty) return;
    final between = original.substring(cursor, offset);
    final supplements = <String>[];
    // Whole-recording refinement may already contain words for this interval.
    var after = 0;
    for (final text in pending) {
      final match = between.indexOf(text, after);
      if (match >= 0) {
        after = match + text.length;
      } else {
        supplements.add(text);
      }
    }
    if (supplements.isNotEmpty) (addAt[offset] ??= []).addAll(supplements);
    pending.clear();
  }

  for (final row in rows) {
    if (!row.source.isTranscript) continue;
    final text = row.displayText.trim();
    if (text.isEmpty) continue;
    if (row.source.type == gapTranscriptType) {
      pending.add(text);
      continue;
    }
    final offset = original.indexOf(text, cursor);
    if (offset < 0) continue;
    if (pending.isNotEmpty && original.indexOf(text, offset + 1) >= 0) continue;
    insertBefore(offset);
    cursor = offset + text.length;
  }
  insertBefore(original.length);
  if (addAt.isEmpty) return original;
  final result = StringBuffer();
  var start = 0;
  for (final entry in addAt.entries) {
    result.write(original.substring(start, entry.key));
    if (result.isNotEmpty &&
        (entry.key < 2 || !original.startsWith('\n\n', entry.key - 2))) {
      result.write('\n\n');
    }
    result.write(entry.value.join('\n\n'));
    if (entry.key < original.length) result.write('\n\n');
    start = entry.key;
  }
  result.write(original.substring(start));
  return result.toString();
}
