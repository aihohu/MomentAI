import 'package:momentai/l10n/app_localization.dart';

import '../core/ai/ai_models.dart';
import '../core/ai/ai_request.dart';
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
  return AiSourceSnapshot(
    sessionId: session.sessionId,
    title: session.title.isEmpty ? l10n.untitledRecording : session.title,
    text: canonical.fullText,
    usesFallbackTitle: session.title.isEmpty,
    segments: [
      for (final row in projection.items)
        if (canCiteTimelineItem(session, refinement, row))
          AiSourceSegment(
            segmentId: row.source.playbackId,
            startSample: row.source.sampleOffset,
            text: row.displayText,
          ),
    ],
    speakerText: speakers == null
        ? null
        : speakerSessionText(canonical: canonical, document: speakers),
    textLayer: canonical.defaultTextLayer == TimelineTextLayer.refined
        ? (canonical.availability == TimelineDisplayAvailability.partial
              ? l10n.refinedTextWithSomeOriginalSegments
              : l10n.refinedText)
        : l10n.originalTranscript,
    hasGaps:
        session.hasConfirmedGaps ||
        session.status == SessionStatus.completedWithGaps ||
        pendingTranscriptionGaps(timeline).isNotEmpty,
  );
}

/// Shared by answer creation and navigation, which can happen after a re-transcription.
bool canCiteTimelineItem(
  SessionSummary session,
  FullTextRefinementSnapshot refinement,
  TimelineDisplayItem item,
) {
  final source = item.source;
  if (!source.isTranscript ||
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

/// Saved versions include translated layer labels and, for untitled records,
/// the display title. A change of interface language alone is not an edit.
Set<String> displayVersionsForAiSources(
  List<AiSourceSnapshot> sources, {
  Set<String> untitledIds = const {},
}) {
  final versions = <String>{};
  final current = l10n;
  for (final locale in AppLocalizations.supportedLocales) {
    final strings = lookupAppLocalizations(locale);
    final layers = {
      current.originalTranscript: strings.originalTranscript,
      current.refinedText: strings.refinedText,
      current.refinedTextWithSomeOriginalSegments:
          strings.refinedTextWithSomeOriginalSegments,
    };
    versions.add(
      aiSourceSetFingerprint([
        for (final source in sources)
          source.fingerprintWithLabels(
            title:
                source.usesFallbackTitle ||
                    untitledIds.contains(source.sessionId)
                ? strings.untitledRecording
                : source.title,
            textLayer: layers[source.textLayer] ?? source.textLayer,
          ),
      ]),
    );
  }
  return versions;
}
