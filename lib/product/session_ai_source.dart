import 'package:momentai/l10n/app_localization.dart';

import '../core/ai/ai_models.dart';
import '../core/ai/ai_request.dart';
import '../core/asr/word_timing.dart';
import '../core/session/session_experience_gateway.dart';
import '../domain/session/session_summary.dart';
import '../domain/speaker/speaker_diarization.dart';
import '../domain/timeline/timeline_item.dart';
import '../domain/timeline/transcription_gap.dart';
import '../domain/transcript/refined_full_text.dart';
import 'app_coordinator.dart';
import 'canonical_session_text.dart';
import 'speaker_session_text.dart';
import 'timeline_display_item.dart';

Future<AiSourceSnapshot> loadSessionAiSource({
  required String sessionId,
  required AppCoordinator coordinator,
  required SessionExperienceGateway gateway,
  SessionSummary? expectedRecording,
}) async {
  if (coordinator.hasActiveCapture ||
      gateway.isTranscriptionFinishing(sessionId)) {
    throw AiFailure(l10n.recordingOrLiveTranscriptionIsStillFinishing);
  }
  final session = await coordinator.sessionRepository.getSession(sessionId);
  // A delayed post-recording task belongs to the recording that just ended.
  // A later import may reuse the same ID after that recording was deleted.
  if (session.sessionId != sessionId ||
      (expectedRecording != null &&
          (session.directory != expectedRecording.directory ||
              !session.startedAt.isAtSameMomentAs(
                expectedRecording.startedAt,
              )))) {
    throw AiFailure(l10n.summaryReviewChanged);
  }
  final timeline = await gateway.timeline(session.directory);
  final refinement = await gateway.fullTextRefinement(session.directory);
  final speakers = await gateway.speakerDiarization(session.directory);
  return sessionAiSource(
    session: session,
    timeline: timeline,
    refinement: refinement,
    speakers: speakers.document,
  );
}

/// Read-only bridge from the product's canonical text to the shared AI layer.
AiSourceSnapshot sessionAiSource({
  required SessionSummary session,
  required List<TimelineItem> timeline,
  required FullTextRefinementSnapshot refinement,
  SpeakerDiarizationDocument? speakers,
}) {
  if (session.status != SessionStatus.completed &&
      session.status != SessionStatus.completedWithGaps) {
    throw AiFailure(l10n.finishSavingTheRecordingBeforeUsingAi);
  }
  final refinedSessionId = refinement.document?.sessionId ?? '';
  if (refinedSessionId.isNotEmpty && refinedSessionId != session.sessionId) {
    throw AiFailure(l10n.aiTranscriptRecordingMismatch);
  }
  final canonical = canonicalSessionText(
    timeline: timeline,
    refinement: refinement,
  );
  if (speakers != null &&
      (speakers.sessionId != session.sessionId ||
          speakers.sourceAudioSamples != session.durationSamples)) {
    throw AiFailure(l10n.speakerResultsDoNotMatchThisRecording);
  }
  // Preserve the canonical text/remote payload, including the continuous
  // refined text. Only the local reader needs timing for imported ASR windows.
  final projection = projectTimelineForDisplay(
    timeline: timeline,
    refinement: refinement,
    preference: TimelineTextPreference.refined,
    includePostSegments: true,
  );
  final layer = canonical.defaultTextLayer == TimelineTextLayer.refined
      ? (canonical.availability == TimelineDisplayAvailability.partial
            ? AiSourceLayer.partial
            : AiSourceLayer.refined)
      : AiSourceLayer.original;
  final combined =
      (refinement.document?.localFromSample != null &&
          canonical.defaultTextLayer == TimelineTextLayer.refined) ||
      projection.items.any((row) => row.source.type == gapTranscriptType);
  return AiSourceSnapshot(
    sessionId: session.sessionId,
    title: session.title.isEmpty ? l10n.untitledRecording : session.title,
    text: canonical.fullText,
    usesFallbackTitle: session.title.isEmpty,
    segments: citationSegments(session, timeline, refinement, projection),
    speakerText: speakers == null
        ? null
        : speakerSessionText(canonical: canonical, document: speakers),
    layer: layer,
    textLayer: combined ? l10n.sessionTranscriptLabel : layer.label(l10n),
    hasGaps:
        session.hasConfirmedGaps ||
        session.status == SessionStatus.completedWithGaps ||
        pendingTranscriptionGaps(timeline).isNotEmpty,
  );
}

/// Construct the same local-only evidence at generation and replay. Short
/// silences are distinct from a recorded gap, pause or recognition switch.
List<AiSourceSegment> citationSegments(
  SessionSummary session,
  List<TimelineItem> timeline,
  FullTextRefinementSnapshot refinement,
  TimelineDisplayProjection projection,
) {
  final tokens = RefinedWordTiming(
    refinement.document?.canonicalTokens ?? const [],
  );
  final coverage = _PassageCoverage(session, timeline);
  final rows = <AiSourceSegment>[];
  TimelineDisplayItem? last;
  for (final item in projection.items) {
    final row = item.source;
    if (!row.isTranscript) continue;
    if (!canCiteTimelineItem(session, refinement, item) ||
        coverage.crossesBreak(row.sampleOffset, row.endSample)) {
      last = null;
      continue;
    }
    final previous = last;
    final joins =
        coverage.verified &&
        previous != null &&
        previous.textLayer == item.textLayer &&
        _sameSource(session, previous.source, row) &&
        !coverage.crossesBreak(previous.source.sampleOffset, row.endSample);
    WordStarts timing = const {};
    if (coverage.verified) {
      if (item.textLayer == TimelineTextLayer.refined &&
          row.type != gapTranscriptType) {
        timing = tokens.read(row.sampleOffset, row.endSample, item.displayText);
      } else if (row.isBailianFinal &&
          session.importedFromSessionId.isEmpty &&
          row.eventId == 'bailian_${session.sessionId}_${row.sampleOffset}') {
        timing = LiveWordTiming.recent.read(
          session.sessionId,
          row.sampleOffset,
          row.endSample,
          item.displayText,
        );
      }
    }
    rows.add(
      AiSourceSegment(
        segmentId: row.playbackId,
        startSample: row.sampleOffset,
        endSample: row.endSample,
        text: item.displayText,
        mayJoinPrevious: joins,
        wordStarts: timing,
      ),
    );
    last = item;
  }
  return rows;
}

// The timeline already attests the recorded interval. Silence between
// consecutive results from one known recognizer is not an audio loss.
// Older projections with no recognizer identity retain the short seam rule.
bool _sameSource(SessionSummary session, TimelineItem a, TimelineItem b) {
  if (a.type != b.type ||
      a.isBailianFinal != b.isBailianFinal ||
      a.type == gapTranscriptType ||
      a.recognizer != b.recognizer) {
    return false;
  }
  final recognizer = a.recognizer;
  if (recognizer?.finalText == false) return false;
  final identified =
      a.sourceSessionId == session.sessionId &&
      b.sourceSessionId == session.sessionId &&
      recognizer != null &&
      recognizer.source.trim().isNotEmpty &&
      recognizer.source != 'unknown' &&
      recognizer.source != 'import' &&
      recognizer.model.trim().isNotEmpty &&
      recognizer.model != 'unknown' &&
      recognizer.finalText == true;
  return identified || b.sampleOffset - a.endSample <= 2 * 16000;
}

// Always inspect raw events. A projection may hide a pause, a completed
// repair, or regular system events. Audio and transcript ranges are half-open.
class _PassageCoverage {
  _PassageCoverage(SessionSummary session, List<TimelineItem> timeline) {
    final gaps = TranscriptionGapIndex(timeline);
    verified =
        !session.showAudioGapWarning &&
        !session.recoveryGapUnconfirmed &&
        (!session.hasTranscriptionGaps || gaps.pending.isNotEmpty);
    for (final t in timeline) {
      final type = t.type;
      if (type == cloudGapEventType || type == filledGapEventType) {
        final range = transcriptionGapRange(t);
        if (t.kind != 'event' ||
            !t.hasSampleOffset ||
            range == null ||
            range.end > session.durationSamples ||
            (t.sourceSessionId != null &&
                t.sourceSessionId != session.sessionId) ||
            (type == filledGapEventType && !gaps.fills.containsKey(range))) {
          verified = false;
          if (range != null) _missing.add(range);
          continue;
        }
        if (type == filledGapEventType) continue;
        if (gaps.fills.containsKey(range)) {
          // A local supplement can be read on its own. Do not join across
          // that recognition boundary, even after the warning disappears.
          _cuts.addAll([range.start, range.end]);
        } else {
          _missing.add(range);
        }
      } else if (t.kind == 'event' &&
          (type.startsWith('audio_interruption_') ||
              type.startsWith('user_pause_') ||
              type == 'session_recovered' ||
              type.contains('gap') ||
              type.contains('overflow'))) {
        if (!t.hasSampleOffset ||
            t.sampleOffset < 0 ||
            t.sampleOffset > session.durationSamples) {
          verified = false;
        }
        _cuts.add(t.sampleOffset);
      }
    }
  }

  late bool verified;
  final _missing = <GapRange>[];
  final _cuts = <int>[];
  bool crossesBreak(int start, int end) =>
      _missing.any((g) => g.start < end && g.end > start) ||
      _cuts.any((at) => at > start && at < end);
}

/// Shared by answer creation and navigation, which can happen after a re-transcription.
bool canCiteTimelineItem(
  SessionSummary session,
  FullTextRefinementSnapshot refinement,
  TimelineDisplayItem item,
) {
  final source = item.source;
  if (!source.isTranscript ||
      (source.sourceSessionId != null &&
          source.sourceSessionId != session.sessionId) ||
      !source.hasSampleOffset ||
      source.sampleOffset < 0 ||
      source.endSample <= source.sampleOffset ||
      source.endSample > session.durationSamples ||
      item.displayText.trim().isEmpty) {
    return false;
  }
  if (item.textLayer != TimelineTextLayer.refined ||
      source.type == gapTranscriptType) {
    return true;
  }
  final document = refinement.document;
  return document != null &&
      document.sessionId == session.sessionId &&
      document.sampleRate == 16000 &&
      document.sourceAudioSamples == session.durationSamples;
}

Set<String> displayVersionsForAiSources(List<AiSourceSnapshot> sources) =>
    AiSourceVersions(sources).all;
