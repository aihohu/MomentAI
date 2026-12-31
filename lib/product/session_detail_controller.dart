import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../core/session/session_experience_gateway.dart';
import '../core/session/session_transfer_gateway.dart';
import '../domain/audio/playback_snapshot.dart';
import '../domain/session/session_export_result.dart';
import '../domain/session/session_summary.dart';
import '../domain/speaker/speaker_diarization.dart';
import '../domain/timeline/timeline_item.dart';
import '../domain/timeline/transcription_gap.dart';
import '../domain/transcript/refined_full_text.dart';
import 'full_text_search.dart';
import 'timeline_display_item.dart';

class SessionDetailController extends ChangeNotifier {
  SessionDetailController({
    required this._session,
    required this.gateway,
    this.transferGateway = const NativeSessionTransferGateway(),
    bool waitForPlaybackStart = false,
  }) : _acceptPlaybackEvents = !waitForPlaybackStart;

  SessionSummary _session;
  SessionSummary get session => _session;
  int _exportVersion = 0;

  void updateSession(SessionSummary next) {
    if (_disposed ||
        next.sessionId != session.sessionId ||
        next.directory != session.directory) {
      return;
    }
    final changed = session.title != next.title;
    _session = next;
    if (changed) {
      _invalidateExport();
      notifyListeners();
    }
  }

  void _invalidateExport() {
    _exportVersion++;
    exportResult = null;
    exportNotice = null;
  }

  final SessionExperienceGateway gateway;
  final SessionTransferGateway transferGateway;

  List<TimelineItem> timeline = const [];
  bool hasCloudFullText = false;
  // The player and reader share the same post-transcription anchors.
  // A player tick alone must never rehash a long transcript.
  final _projections = <TimelineTextPreference, TimelineDisplayProjection>{};
  List<TimelineItem>? _visiblePlaybackTimeline;

  TimelineDisplayProjection projection(TimelineTextPreference preference) =>
      _projections.putIfAbsent(
        preference,
        () => projectTimelineForDisplay(
          timeline: timeline,
          refinement: fullTextRefinement,
          preference: preference,
          includePostSegments: true,
        ),
      );

  void _resetProjection() {
    _projections.clear();
    _visiblePlaybackTimeline = null;
  }

  PlaybackSnapshot playback = PlaybackSnapshot.idle();
  SessionExportResult? exportResult;
  FullTextRefinementSnapshot fullTextRefinement =
      const FullTextRefinementSnapshot.unavailable();
  SpeakerDiarizationSnapshot speakerDiarization =
      const SpeakerDiarizationSnapshot.unavailable();
  Object? timelineError;
  Object? playbackError;
  SessionTransferFailure? exportError;
  String? exportNotice;
  String? _tappedTimelineId;
  String? currentPlaybackItemId;
  bool loadingTimeline = true;
  bool loadingFullTextRefinement = true;
  bool loadingSpeakerDiarization = true;
  bool speakerDiarizationBusy = false;
  bool speakerAnalysisWasCancelled = false;
  SpeakerIssue? speakerEditError;
  bool playbackBusy = false;
  static const playbackSpeeds = [0.75, 1.0, 1.25, 1.5, 2.0];
  double playbackSpeed = 1;
  bool _acceptPlaybackEvents;
  int _idlePositionSample = 0;
  Completer<void>? _speakerPreviewEnd;
  bool _speakerPreviewInterrupted = false;
  static const _previewAnchorType = 'speaker-preview';
  int _previewSequence = 0;
  String? _previewAnchorId;
  String? _previewError;
  int get playbackDurationMs =>
      playback.isPrepared ? playback.durationMs : session.durationMs;
  int get playbackPositionMs =>
      playback.isIdle ? _idlePositionSample ~/ 16 : playback.positionMs;
  PlaybackSoundSettings playbackSound = const PlaybackSoundSettings();
  PlaybackSoundSettings _savedSound = const PlaybackSoundSettings();
  PlaybackSoundSettings? _pendingSound;
  bool soundLoading = true;
  bool soundSaving = false;
  Object? soundError;

  bool exporting = false;
  bool sharing = false;

  StreamSubscription<PlaybackSnapshot>? _playbackSubscription;
  Future<void>? _speakerDiarizationRefresh;
  Future<void>? _timelineRefresh;
  Future<void>? _fullTextRefresh;
  bool _disposed = false;
  Timer? _speakerProgressTimer;
  bool _readingSpeakerProgress = false;

  bool get canPlay =>
      session.status == SessionStatus.completed ||
      (session.status == SessionStatus.completedWithGaps &&
          (session.durationMs > 0 || session.durationSamples > 0));

  Future<void> initialize() async {
    _playbackSubscription ??= gateway.playbackEvents.listen(
      _handlePlaybackEvent,
      onError: (Object error) {
        if (_disposed) return;
        if (_speakerPreviewEnd != null) {
          _speakerPreviewInterrupted = true;
          stopSpeakerPreview();
        }
        playbackError = error;
        notifyListeners();
      },
    );
    unawaited(loadPlaybackSound());
    await refreshContent();
  }

  void _invalidateExportIfChanged(
    Map<String, Object?> Function()? previous,
    Map<String, Object?> Function()? next,
  ) {
    // Native refreshes can return new objects containing the same saved data.
    if ((exportResult != null || exporting) &&
        jsonEncode(previous?.call()) != jsonEncode(next?.call())) {
      _invalidateExport();
    }
  }

  /// A poll started before the atomic fill may still contain the old gap.
  Future<void> refreshAfterRepair() async {
    await Future.wait([?_timelineRefresh, ?_fullTextRefresh]);
    if (!_disposed) await refreshContent();
  }

  Future<void> refreshContent() => Future.wait([
    refreshTimeline(),
    refreshFullTextRefinement(),
    refreshSpeakerDiarization(),
  ]);

  Future<void> refreshSpeakerDiarization() {
    if (speakerDiarizationBusy) return Future<void>.value();
    final existing = _speakerDiarizationRefresh;
    if (existing != null) return existing;
    if (_disposed) return Future<void>.value();
    late final Future<void> refresh;
    refresh = _refreshSpeakerDiarization().whenComplete(() {
      if (identical(_speakerDiarizationRefresh, refresh)) {
        _speakerDiarizationRefresh = null;
      }
    });
    _speakerDiarizationRefresh = refresh;
    return refresh;
  }

  Future<void> _refreshSpeakerDiarization() async {
    if (!_disposed) notifyListeners();
    try {
      final snapshot = await gateway.speakerDiarization(session.directory);
      if (_disposed) return;
      _invalidateExportIfChanged(
        speakerDiarization.document?.toMap,
        snapshot.document?.toMap,
      );
      speakerDiarization = snapshot;
      loadingSpeakerDiarization = false;
      notifyListeners();
      if (snapshot.status == SpeakerDiarizationStatus.processing) {
        _startSpeakerProgress();
        final document = await gateway.analyzeSpeakers(
          sessionId: session.sessionId,
          directory: session.directory,
          requestedSpeakerCount: snapshot.requestedSpeakerCount,
        );
        if (_disposed) return;
        _invalidateExportIfChanged(
          speakerDiarization.document?.toMap,
          document.toMap,
        );
        speakerDiarization = SpeakerDiarizationSnapshot(
          status: SpeakerDiarizationStatus.ready,
          document: document,
          requestedSpeakerCount: document.requestedSpeakerCount,
        );
      }
    } on SpeakerAnalysisCancelled {
      await _restoreAfterSpeakerCancellation(speakerDiarization.document);
    } catch (error) {
      var previous = speakerDiarization.document;
      try {
        previous ??= (await gateway.speakerDiarization(
          session.directory,
        )).document;
      } catch (_) {}
      if (_disposed) return;
      speakerDiarization = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.failed,
        document: previous,
        issue: SpeakerIssue.from(error, fallback: SpeakerIssue.unreadable),
      );
    } finally {
      _speakerProgressTimer?.cancel();
      loadingSpeakerDiarization = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> analyzeSpeakers({
    int? requestedSpeakerCount,
    bool forceRebuild = false,
  }) async {
    if (!canPlay ||
        speakerDiarizationBusy ||
        exporting ||
        sharing ||
        _disposed) {
      return;
    }
    speakerAnalysisWasCancelled = false;
    final previousDocument = speakerDiarization.document;
    speakerEditError = null;
    speakerDiarizationBusy = true;
    speakerDiarization = SpeakerDiarizationSnapshot.processing(
      document: previousDocument,
      requestedSpeakerCount: requestedSpeakerCount,
    );
    notifyListeners();
    _startSpeakerProgress();
    try {
      final document = await gateway.analyzeSpeakers(
        sessionId: session.sessionId,
        directory: session.directory,
        requestedSpeakerCount: requestedSpeakerCount,
        forceRebuild: forceRebuild,
      );
      _invalidateExport();
      speakerDiarization = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: document,
        requestedSpeakerCount: document.requestedSpeakerCount,
      );
    } on SpeakerAnalysisCancelled {
      await _restoreAfterSpeakerCancellation(previousDocument);
    } catch (error) {
      speakerDiarization = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.failed,
        document: previousDocument,
        requestedSpeakerCount: requestedSpeakerCount,
        issue: SpeakerIssue.from(error, fallback: SpeakerIssue.analysisFailed),
      );
    } finally {
      _speakerProgressTimer?.cancel();
      speakerDiarizationBusy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _restoreAfterSpeakerCancellation(
    SpeakerDiarizationDocument? previous,
  ) async {
    if (_disposed) return;
    speakerAnalysisWasCancelled = true;
    try {
      speakerDiarization = await gateway.speakerDiarization(session.directory);
    } catch (_) {
      speakerDiarization = previous == null
          ? const SpeakerDiarizationSnapshot.unavailable()
          : SpeakerDiarizationSnapshot(
              status: SpeakerDiarizationStatus.ready,
              document: previous,
            );
    }
  }

  void cancelSpeakerAnalysis() {
    final current = speakerDiarization;
    if (_disposed ||
        current.status != SpeakerDiarizationStatus.processing ||
        !gateway.cancelSpeakerAnalysis(session.directory)) {
      return;
    }
    speakerDiarization = SpeakerDiarizationSnapshot.processing(
      document: current.document,
      requestedSpeakerCount: current.requestedSpeakerCount,
      cancelling: true,
    );
    notifyListeners();
  }

  void _startSpeakerProgress() {
    _speakerProgressTimer?.cancel();
    _speakerProgressTimer = Timer.periodic(const Duration(seconds: 1), (
      _,
    ) async {
      if (_disposed || _readingSpeakerProgress) return;
      _readingSpeakerProgress = true;
      try {
        final snapshot = await gateway.speakerDiarization(session.directory);
        if (!_disposed &&
            _speakerProgressTimer?.isActive == true &&
            speakerDiarization.status == SpeakerDiarizationStatus.processing &&
            snapshot.status == SpeakerDiarizationStatus.processing &&
            (!speakerDiarization.cancelling || snapshot.cancelling)) {
          speakerDiarization = snapshot;
          notifyListeners();
        }
      } catch (_) {
        // The joined analysis future owns failures.
      } finally {
        _readingSpeakerProgress = false;
      }
    });
  }

  Future<void> deleteSpeakerDiarization() async {
    if (speakerDiarizationBusy || exporting || sharing || _disposed) return;
    speakerAnalysisWasCancelled = false;
    final previous = speakerDiarization;
    speakerEditError = null;
    speakerDiarizationBusy = true;
    notifyListeners();
    try {
      await gateway.deleteSpeakerDiarization(session.directory);
      _invalidateExport();
      speakerDiarization = const SpeakerDiarizationSnapshot.unavailable();
    } catch (error) {
      speakerDiarization = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.failed,
        document: previous.document,
        issue: SpeakerIssue.from(error, fallback: SpeakerIssue.removeFailed),
      );
    } finally {
      speakerDiarizationBusy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> rebuildSpeakerDiarization({int? requestedSpeakerCount}) =>
      analyzeSpeakers(
        requestedSpeakerCount: requestedSpeakerCount,
        forceRebuild: true,
      );

  Future<bool> editSpeakers(
    SpeakerDiarizationDocument expectedDocument,
    SpeakerEdit edit,
  ) async {
    if (!canPlay ||
        speakerDiarizationBusy ||
        exporting ||
        sharing ||
        _disposed ||
        speakerDiarization.status == SpeakerDiarizationStatus.processing) {
      return false;
    }
    speakerDiarizationBusy = true;
    speakerEditError = null;
    notifyListeners();
    try {
      final document = await gateway.editSpeakers(
        session.directory,
        expectedDocument: expectedDocument,
        edit: edit,
      );
      _invalidateExport();
      speakerDiarization = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: document,
        requestedSpeakerCount: document.requestedSpeakerCount,
      );
      return true;
    } catch (error) {
      speakerEditError = SpeakerIssue.from(
        error,
        fallback: SpeakerIssue.editFailed,
      );
      try {
        final latest = await gateway.speakerDiarization(session.directory);
        if (latest.document != null) speakerDiarization = latest;
      } catch (_) {}
      return false;
    } finally {
      speakerDiarizationBusy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> refreshFullTextRefinement() => _fullTextRefresh ??=
      _refreshFullTextRefinement().whenComplete(() => _fullTextRefresh = null);

  Future<void> _refreshFullTextRefinement() async {
    if (loadingFullTextRefinement && !_disposed) notifyListeners();
    try {
      final next = await gateway.fullTextRefinement(session.directory);
      if (_disposed) return;
      _invalidateExportIfChanged(
        fullTextRefinement.document?.toMap,
        next.document?.toMap,
      );
      fullTextRefinement = next;
    } catch (_) {
      fullTextRefinement = FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.failed,
        message: l10n.postRunFailed,
      );
    } finally {
      _resetProjection();
      _syncCurrentPlaybackItem();
      loadingFullTextRefinement = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> refreshTimeline() => _timelineRefresh ??= _refreshTimeline()
      .whenComplete(() => _timelineRefresh = null);

  Future<void> _refreshTimeline() async {
    timelineError = null;
    if (loadingTimeline) notifyListeners();
    try {
      final next = await gateway.timeline(session.directory);
      if (_disposed) return;
      // Stable input identities preserve long-text and timeline projection
      // caches while the poll observes an unchanged saved recording.
      if (!_sameTimeline(timeline, next)) {
        timeline = next;
        hasCloudFullText = hasCompleteCloudTranscript(next);
        _resetProjection();
        _invalidateExport();
      }
      _syncCurrentPlaybackItem();
    } catch (error) {
      timelineError = error;
    } finally {
      loadingTimeline = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> playFrom(TimelineItem item, {int? citationSample}) =>
      _runPlayback(() async {
        if (!canPlay) throw StateError(l10n.anActiveRecordingCannotBePlayed);
        _acceptPlaybackEvents = true;
        final next = await gateway.startPlayback(
          session.directory,
          sampleOffset:
              citationSample != null &&
                  item.isTranscript &&
                  citationSample >= item.sampleOffset &&
                  citationSample < item.endSample
              ? citationSample
              : item.sampleOffset,
          anchorId: item.playbackId,
          anchorType: item.isTranscript ? 'transcript' : item.type,
          speed: playbackSpeed,
        );
        _tappedTimelineId = item.playbackId;
        _applyPlaybackSnapshot(next);
      });

  /// Borrow the committed-audio transport without exposing the audition
  /// playhead to the detail reader or changing its selected timeline item.
  Future<void> auditionSpeaker(SpeakerDiarizationSegment clip) async {
    if (!canPlay || _disposed || playbackBusy || _speakerPreviewEnd != null) {
      return;
    }
    final end = _speakerPreviewEnd = Completer<void>();
    _speakerPreviewInterrupted = false;
    _previewError = null;
    final id = _previewAnchorId = '${clip.speakerId}:${++_previewSequence}';
    var saved = playback;
    final wasPlaying = saved.isPlaying;
    var borrowed = false;
    try {
      if (wasPlaying) {
        saved = await gateway.pausePlayback();
      }
      if (_disposed || end.isCompleted) return;
      borrowed = true;
      final started = await gateway.startPlayback(
        session.directory,
        sampleOffset: clip.startSample,
        endSample: clip.endSample,
        anchorId: id,
        anchorType: _previewAnchorType,
      );
      if (!started.isPlaying || started.error != null) {
        if (started.error != null) throw StateError(started.error!);
        return;
      }
      await end.future;
      if (_previewError != null) throw StateError(_previewError!);
    } finally {
      try {
        if (!_disposed && saved.isPrepared && (borrowed || wasPlaying)) {
          final restored = await gateway.startPlayback(
            session.directory,
            sampleOffset: saved.positionSample,
            anchorId: saved.anchorId,
            anchorType: saved.anchorType,
            speed: playbackSpeed,
            playImmediately: wasPlaying && !_speakerPreviewInterrupted,
          );
          _applyPlaybackSnapshot(restored);
        } else if (!_disposed && borrowed) {
          await gateway.stopPlayback();
        }
      } catch (error) {
        if (!_disposed) {
          playback = PlaybackSnapshot.idle();
          _idlePositionSample = saved.positionSample;
          playbackError = error;
          await gateway.stopPlayback();
        }
        rethrow;
      } finally {
        _speakerPreviewEnd = null;
        _previewAnchorId = null;
        if (!_disposed) notifyListeners();
      }
    }
  }

  void stopSpeakerPreview() {
    final end = _speakerPreviewEnd;
    if (end != null && !end.isCompleted) end.complete();
  }

  Future<void> togglePlayback() => _runPlayback(() async {
    if (!canPlay) throw StateError(l10n.anActiveRecordingCannotBePlayed);
    if (playback.isIdle) {
      _acceptPlaybackEvents = true;
      _tappedTimelineId = null;
      _applyPlaybackSnapshot(
        await gateway.startPlayback(
          session.directory,
          sampleOffset: _idlePositionSample < _sessionSamples
              ? _idlePositionSample
              : 0,
          anchorId: session.sessionId,
          anchorType: 'session',
          speed: playbackSpeed,
        ),
      );
    } else if (playback.isPlaying) {
      _applyPlaybackSnapshot(await gateway.pausePlayback());
    } else if (playback.isPaused || playback.isCompleted) {
      _applyPlaybackSnapshot(await gateway.resumePlayback());
    }
  });

  int get _sessionSamples => session.durationSamples > 0
      ? session.durationSamples
      : session.durationMs * 16;

  /// A citation can sit between millisecond ticks. Retain its exact sample
  /// without starting or seeking the native player on another detail route.
  void cueCitationAtSample(int sample) {
    if (_disposed || !canPlay || !playback.isIdle) return;
    if (sample < 0 || sample >= _sessionSamples) return;
    _idlePositionSample = sample;
    notifyListeners();
  }

  Future<void> seekToMs(int positionMs) => _runPlayback(() async {
    if (!canPlay || playbackDurationMs <= 0) return;
    _tappedTimelineId = null;
    final targetMs = positionMs.clamp(0, playbackDurationMs);
    if (playback.isIdle) {
      // Before first play the native transport has no audio track to seek.
      _idlePositionSample = targetMs == playbackDurationMs
          ? _sessionSamples
          : targetMs * 16;
      return;
    }
    final sampleRate = playback.sampleRate > 0 ? playback.sampleRate : 16_000;
    final sample = targetMs == playbackDurationMs
        ? playback.durationSamples
        : targetMs * sampleRate ~/ 1_000;
    _applyPlaybackSnapshot(await gateway.seekPlayback(sample));
  });

  Future<void> setPlaybackSpeed(double speed) => _runPlayback(() async {
    if (!playbackSpeeds.contains(speed) || speed == playbackSpeed) return;
    if (playback.isPrepared) await gateway.setPlaybackSpeed(speed);
    if (!_disposed) playbackSpeed = speed;
  }, stopOnError: false);

  Future<void> stopPlayback() => _runPlayback(() async {
    _applyPlaybackSnapshot(await gateway.stopPlayback());
  });

  Future<void> loadPlaybackSound() async {
    if (_disposed || soundSaving) return;
    soundLoading = true;
    soundError = null;
    if (!_disposed) notifyListeners();
    try {
      final settings = await gateway.getPlaybackSound();
      if (_disposed) return;
      playbackSound = _savedSound = settings;
    } catch (error) {
      soundError = error;
    } finally {
      soundLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> setPlaybackSound(PlaybackSoundSettings settings) async {
    if (_disposed || soundLoading || !settings.volume.isFinite) return;
    playbackSound = PlaybackSoundSettings(
      volume: settings.volume.clamp(0.0, 1.0),
      enhanced: settings.enhanced,
    );
    _pendingSound = playbackSound;
    soundError = null;
    notifyListeners();
    if (soundSaving) return;
    soundSaving = true;
    // Serialize native updates, retaining the latest slider position during a write.
    while (_pendingSound != null) {
      final requested = _pendingSound!;
      _pendingSound = null;
      try {
        _savedSound = await gateway.setPlaybackSound(requested);
        if (_pendingSound == null) playbackSound = _savedSound;
        soundError = null;
      } catch (error) {
        soundError = error;
        if (_pendingSound == null) playbackSound = _savedSound;
      }
    }
    soundSaving = false;
    if (!_disposed) notifyListeners();
  }

  Future<void> generateExport() async {
    if (!session.exportAvailable ||
        exporting ||
        sharing ||
        speakerDiarizationBusy ||
        speakerDiarization.status == SpeakerDiarizationStatus.processing) {
      return;
    }
    exporting = true;
    exportResult = null;
    exportError = null;
    exportNotice = null;
    notifyListeners();
    try {
      final version = _exportVersion;
      final result = await gateway.exportSession(session.directory);
      if (!_disposed && version == _exportVersion) exportResult = result;
    } catch (error) {
      exportError = SessionTransferFailure.from(
        error,
        SessionTransferFailure.exportFile,
      );
    } finally {
      exporting = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> shareExport() async {
    final result = exportResult;
    if (result == null ||
        sharing ||
        exporting ||
        speakerDiarizationBusy ||
        speakerDiarization.status == SpeakerDiarizationStatus.processing) {
      return;
    }
    sharing = true;
    exportError = null;
    exportNotice = null;
    notifyListeners();
    try {
      await gateway.shareExport(result.archivePath);
    } catch (error) {
      exportError = SessionTransferFailure.from(
        error,
        SessionTransferFailure.share,
      );
    } finally {
      sharing = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> shareStandalone(SessionShareFormat format) async {
    if (!session.exportAvailable ||
        sharing ||
        exporting ||
        _disposed ||
        speakerDiarizationBusy ||
        speakerDiarization.status == SpeakerDiarizationStatus.processing) {
      return;
    }
    sharing = true;
    exportError = null;
    exportNotice = null;
    notifyListeners();
    try {
      String? readingText;
      if (format == SessionShareFormat.text ||
          format == SessionShareFormat.markdown) {
        await _awaitShareText();
        if (_disposed) return;
        if (format == SessionShareFormat.text ||
            timeline.any((i) => i.type == filledGapEventType)) {
          readingText = _readingText;
        }
      }
      await transferGateway.shareSession(
        session.sessionId,
        format,
        readingText: readingText,
      );
    } catch (error) {
      exportError = SessionTransferFailure.from(
        error,
        SessionTransferFailure.share,
      );
    } finally {
      sharing = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> copyFullText() async {
    if (!session.exportAvailable ||
        sharing ||
        exporting ||
        _disposed ||
        speakerDiarizationBusy ||
        speakerDiarization.status == SpeakerDiarizationStatus.processing) {
      return;
    }
    sharing = true;
    exportError = null;
    exportNotice = null;
    notifyListeners();
    var operation = SessionTransferFailure.readText;
    try {
      await _awaitShareText();
      if (_disposed) return;
      final text = await transferGateway.readSessionText(
        session.sessionId,
        readingText: _readingText,
      );
      if (_disposed) return;
      operation = SessionTransferFailure.copyText;
      await Clipboard.setData(ClipboardData(text: text));
      exportNotice = l10n.transcriptCopiedPasteItIntoAnotherApp;
    } catch (error) {
      exportError = SessionTransferFailure.from(error, operation);
    } finally {
      sharing = false;
      if (!_disposed) notifyListeners();
    }
  }

  // A share can be opened while the first detail queries are still running.
  // Wait for the timeline so locally completed gaps are included as well.
  Future<void> _awaitShareText() async {
    await Future.wait([
      if (loadingTimeline || timelineError != null) refreshTimeline(),
      if (loadingFullTextRefinement) refreshFullTextRefinement(),
    ]);
    final error = timelineError;
    if (error != null) throw error;
  }

  String get _readingText => projectFullTextForSearch(
    sessionId: session.sessionId,
    timeline: timeline,
    refinement: fullTextRefinement,
  ).text;

  Future<void> _runPlayback(
    Future<void> Function() operation, {
    bool stopOnError = true,
  }) async {
    if (playbackBusy || _speakerPreviewEnd != null || _disposed) return;
    playbackBusy = true;
    playbackError = null;
    notifyListeners();
    try {
      await operation();
    } catch (error) {
      if (_disposed) return;
      playbackError = error;
      if (!stopOnError) return;
      try {
        playback = await gateway.stopPlayback();
      } catch (_) {
        playback = PlaybackSnapshot.idle();
      }
      _tappedTimelineId = null;
      currentPlaybackItemId = null;
    } finally {
      playbackBusy = false;
      if (!_disposed) notifyListeners();
    }
  }

  void clearPlaybackError() {
    playbackError = null;
    notifyListeners();
  }

  void _handlePlaybackEvent(PlaybackSnapshot value) {
    if (_disposed) return;
    if (value.anchorType == _previewAnchorType) {
      if (value.directory == session.directory &&
          _speakerPreviewEnd != null &&
          value.anchorId == _previewAnchorId &&
          (!value.isPlaying || value.error != null)) {
        _speakerPreviewInterrupted = value.isPaused || value.error != null;
        _previewError = value.error;
        stopSpeakerPreview();
      }
      return;
    }
    if (_speakerPreviewEnd != null || !_acceptPlaybackEvents) return;
    final belongsToSession = value.directory == session.directory;
    final stopsCurrentSession =
        value.isIdle && playback.directory == session.directory;
    if (!belongsToSession && !stopsCurrentSession) return;
    _applyPlaybackSnapshot(value);
    playbackError = value.error;
    notifyListeners();
  }

  void _applyPlaybackSnapshot(PlaybackSnapshot value) {
    if (_disposed) return;
    playback = value;
    _idlePositionSample = 0;
    if (value.isIdle) {
      _tappedTimelineId = null;
      currentPlaybackItemId = null;
      return;
    }
    _syncCurrentPlaybackItem();
  }

  void _syncCurrentPlaybackItem() {
    if (playback.isIdle) {
      currentPlaybackItemId = null;
      return;
    }
    currentPlaybackItemId = timelineItemAtSample(
      _visiblePlaybackTimeline ??= projection(
        TimelineTextPreference.refined,
      ).items.map((entry) => entry.source).toList(growable: false),
      playback.positionSample,
      preferredId: _tappedTimelineId,
    )?.playbackId;
    if (currentPlaybackItemId != null &&
        currentPlaybackItemId != _tappedTimelineId) {
      _tappedTimelineId = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    stopSpeakerPreview();
    _speakerProgressTimer?.cancel();
    unawaited(_playbackSubscription?.cancel());
    // Native playback commands are serialized. Enqueue stop now, before a new
    // page can enqueue play, even when this page's start has not replied yet.
    if (playbackBusy ||
        _speakerPreviewEnd != null ||
        (playback.directory == session.directory && !playback.isIdle)) {
      unawaited(
        gateway.stopPlayback().catchError(
          (Object _) => PlaybackSnapshot.idle(),
        ),
      );
    }
    super.dispose();
  }
}

TimelineItem? timelineItemAtSample(
  List<TimelineItem> timeline,
  int positionSample, {
  String? preferredId,
}) {
  var lower = 0;
  var upper = timeline.length;
  while (lower < upper) {
    final middle = lower + ((upper - lower) >> 1);
    if (timeline[middle].sampleOffset <= positionSample) {
      lower = middle + 1;
    } else {
      upper = middle;
    }
  }
  if (lower == 0) return null;
  final latest = timeline[lower - 1];
  if (preferredId != null) {
    // Flags, transcripts and resume events can share the exact sample.
    for (
      var i = lower - 1;
      i >= 0 && timeline[i].sampleOffset == latest.sampleOffset;
      i--
    ) {
      if (timeline[i].playbackId == preferredId) return timeline[i];
    }
  }
  return latest;
}

bool _sameTimeline(List<TimelineItem> left, List<TimelineItem> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    final a = left[i];
    final b = right[i];
    if (a.kind != b.kind ||
        a.isBailianFinal != b.isBailianFinal ||
        a.sourceSessionId != b.sourceSessionId ||
        a.sampleOffset != b.sampleOffset ||
        a.endSample != b.endSample ||
        a.atMs != b.atMs ||
        a.type != b.type ||
        a.text != b.text ||
        a.endMs != b.endMs ||
        a.sequence != b.sequence ||
        a.eventId != b.eventId ||
        a.captureState != b.captureState ||
        a.assetState != b.assetState ||
        a.assetPath != b.assetPath ||
        a.monotonicElapsedNs != b.monotonicElapsedNs ||
        a.wallTime != b.wallTime ||
        (!mapEquals(a.payload, b.payload) &&
            (a.type != filledGapEventType ||
                jsonEncode(a.payload) != jsonEncode(b.payload)))) {
      return false;
    }
  }
  return true;
}
