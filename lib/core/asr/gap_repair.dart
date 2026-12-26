import 'package:flutter/foundation.dart';

import '../../domain/timeline/timeline_item.dart';
import '../../domain/timeline/transcription_gap.dart';
import '../../domain/transcript/refined_full_text.dart';
import '../session/recording_ports.dart';
import 'full_text_refinement_service.dart';
import 'post_transcription.dart';

/// A silence between final sentences isn't a lost transmission. Only plan
/// repairs for recorded, pending gaps within the cloud part of this capture.
List<GapRange> automaticGapRepairs(
  List<TimelineItem> timeline, {
  int? cloudEnd,
}) {
  const maxSingle = 30 * 16000;
  const maxTotal = 120 * 16000;
  final index = TranscriptionGapIndex(timeline);
  final candidates = <GapRange>[];
  var total = 0;
  for (final item in index.pending) {
    final gap = transcriptionGapRange(item)!;
    if (cloudEnd != null && gap.end > cloudEnd) continue;
    final length = gap.end - gap.start;
    total += length;
    if (total > maxTotal) return const [];
    if (length <= maxSingle && index.uncovered(gap, timeline).isNotEmpty) {
      candidates.add(gap);
    }
  }
  return candidates..sort((a, b) => a.start.compareTo(b.start));
}

/// The persistent source of truth is the pair of timeline events. Only keep
/// progress and actionable error hints for the latest job in memory.
class GapRepairActivity extends ChangeNotifier {
  String? _session;
  bool _running = false;
  final _issues = <GapRange, PostTranscriptionIssue>{};

  bool concerns(String id) => _session == id;
  bool running(String id) => _running && _session == id;
  PostTranscriptionIssue? issue(String id, GapRange gap) =>
      _session == id ? _issues[gap] : null;

  void start(String id) {
    // Each range has its own progress and cancellation handle. Preserve
    // any hints from earlier intervals in this batch.
    if (!running(id)) _issues.clear();
    _session = id;
    _running = true;
    notifyListeners();
  }

  void failed(GapRange gap, PostTranscriptionIssue issue) {
    _issues[gap] = issue;
  }

  void finish() {
    _running = false;
    notifyListeners();
  }
}

/// Manual and automatic runs have the same validation and atomic write. A
/// late cloud final or a concurrent fill must never be overwritten.
Future<bool> commitGapRepair({
  required TranscriptStore store,
  required FullTextRefinementRequest request,
  required RefinedFullTextDocument document,
  required List<TimelineItem> current,
}) async {
  final run = request.run!;
  final gap = run.gap!;
  run.checkCancelled();
  final gaps = TranscriptionGapIndex(current);
  if (gaps.fills.containsKey(gap)) return false;
  if (!gaps.originals.containsKey(gap) ||
      document.sessionId != request.sessionId ||
      document.modelId.trim().isEmpty ||
      request.chunks.isEmpty ||
      request.chunks.last.endSample < gap.end ||
      request.chunks.any(
        (c) =>
            c.sessionId != request.sessionId ||
            c.directory != request.directory ||
            c.sampleRate != 16000,
      )) {
    throw PostTranscriptionError(PostTranscriptionIssue.gapChanged);
  }
  final segments = document.segments;
  // Require every requested window and check against any newer final text.
  composeGapText(
    ranges: request.rangesFor(request.chunks.last.endSample),
    segments: segments,
  );
  final available = gaps.uncovered(gap, current);
  if (segments.any(
    (part) => !available.any(
      (r) => r.start <= part.startSample && part.endSample <= r.end,
    ),
  )) {
    throw PostTranscriptionError(PostTranscriptionIssue.gapChanged);
  }
  run.beginCommit();
  await store.commitStage1Event(
    request.directory,
    type: filledGapEventType,
    sampleOffset: gap.start,
    payload: {
      'fromSample': gap.start,
      'toSample': gap.end,
      'modelId': document.modelId,
      'segments': [
        for (final part in segments)
          {
            'startSample': part.startSample,
            'endSample': part.endSample,
            'text': part.text,
          },
      ],
    },
  );
  return true;
}
