import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../domain/audio/committed_audio_chunk.dart';
import '../../domain/session/capture_snapshot.dart';
import '../../domain/timeline/timeline_item.dart';
import '../../domain/timeline/transcription_gap.dart';
import '../../domain/transcript/transcript_segment.dart';
import '../session/recording_ports.dart';
import 'bailian_recording.dart';
import 'full_text_refinement_service.dart';
import 'gap_repair.dart';
import 'post_transcription.dart';
import 'transcription_provider.dart';

part 'fallback_transcription.dart';

class Stage1TranscriptionController extends ChangeNotifier {
  Stage1TranscriptionController({
    required this.bridge,
    required this.provider,
    this.fullTextRefinementService,
    this.bailian,
    this.shouldWarmUpRealtime,
    bool? enableFaultInjection,
  }) : faultInjectionEnabled = enableFaultInjection ?? kProfileMode;

  final BailianRecording? bailian;
  final Future<bool> Function()? shouldWarmUpRealtime;
  final TranscriptionRuntime bridge;
  final TranscriptionProvider provider;
  final FullTextRefinementService? fullTextRefinementService;
  final bool faultInjectionEnabled;

  TranscriptionWorkerState workerState = const TranscriptionWorkerState(
    status: TranscriptionWorkerStatus.uninitialized,
  );
  TranscriptPartial? partial;
  List<TimelineItem> timeline = const [];
  String? error;
  String? activeSessionId;
  String? activeDirectory;
  bool catchUpRequired = false;
  bool faultOperationInProgress = false;
  bool recoveryCatchUpInProgress = false;
  String? faultStatus;
  String? recoveryStatus;
  String? fullTextRefinementStatus;
  Object? fullTextRefinementError;

  StreamSubscription<CaptureSnapshot>? _runtimeSubscription;
  StreamSubscription<TranscriptionWorkerState>? _stateSubscription;
  StreamSubscription<TranscriptPartial>? _partialSubscription;
  StreamSubscription<TranscriptSegment>? _segmentSubscription;
  StreamSubscription<TranscriptionDiagnosticEvent>? _diagnosticSubscription;
  Future<void>? _startingSession;
  Future<void> _runtimeTail = Future<void>.value();
  Future<void> _refinementTail = Future<void>.value();
  final gapActivity = GapRepairActivity();
  String? _latestCapture;
  PostTranscriptionRun? _automaticGapRun;
  final _postRuns = <String, PostTranscriptionRun>{};
  PostTranscriptionRun? postRun(String sessionId) => _postRuns[sessionId];
  final _refiningSessions = <String>{};

  // A new capture resets the writer, but a previous recording's summary
  // may still be waiting in the background. Keep only the affected range.
  final _unsavedTranscripts = <String, GapRange>{};
  bool hasIncompleteTranscript(String sessionId) =>
      _unsavedTranscripts.containsKey(sessionId);

  // Re-transcribing can replace text without changing native transcript counts.
  // Query caches only live in this process and need no persisted index.
  final _textRevision = <String, int>{};
  int textRevision(String sessionId) => _textRevision[sessionId] ?? 0;

  void _textChanged(String sessionId) {
    _textRevision[sessionId] = textRevision(sessionId) + 1;
  }

  String? _runningRefinementSession;

  bool isRefinementPending(String sessionId) =>
      _refiningSessions.contains(sessionId);
  bool isRefinementRunning(String sessionId) =>
      _runningRefinementSession == sessionId;

  bool get hasPendingRefinements => _refiningSessions.isNotEmpty;

  /// Model changes and speaker analysis must wait for these operations.
  bool get hasActiveWork =>
      activeSessionId != null ||
      hasPendingRefinements ||
      recoveryCatchUpInProgress ||
      faultOperationInProgress;

  bool isSessionFinishing(String sessionId) =>
      activeSessionId == sessionId || _refiningSessions.contains(sessionId);
  Future<void> _diagnosticTail = Future<void>.value();
  Future<void>? _initializationFuture;
  Future<void> _segmentWrites = Future.value();
  Object? _segmentWriteError;
  int? _catchUpFromSample;
  String? _localWorkerSession;
  int _localBoundary = 0;
  _FallbackTranscription? _fallback;
  bool isLocalWorkerActive(String sessionId) =>
      (_localWorkerSession == sessionId ||
          (_fallback?.sessionId == sessionId && _fallback!.started)) &&
      workerState.status == TranscriptionWorkerStatus.transcribing;

  bool _disposed = false;

  int _timelineReadGeneration = 0;
  String? _timelineReadError;
  static const _timelineReadAttempts = 3;

  TranscriptionResilienceControl? get _resilienceControl =>
      provider is TranscriptionResilienceControl
      ? provider as TranscriptionResilienceControl
      : null;

  bool get faultControlsAvailable =>
      faultInjectionEnabled && _resilienceControl != null;

  bool get canInjectFault =>
      faultControlsAvailable &&
      activeSessionId != null &&
      !recoveryCatchUpInProgress &&
      !faultOperationInProgress;

  int get forcedProcessingDelayMs =>
      _resilienceControl?.forcedProcessingDelayMs ?? 0;

  bool get modelFaultActive => _resilienceControl?.modelFaultActive ?? false;

  Future<void> initialize() {
    if (_disposed) {
      return Future<void>.error(
        StateError('Transcription controller is disposed.'),
      );
    }
    return _initializationFuture ??= _initializeOnce();
  }

  Future<void> _initializeOnce() async {
    bailian?.attachFallback(_prepareFallback);
    bailian?.listen();
    String? endedCloudSession;
    _runtimeSubscription = bridge.events.listen((snapshot) {
      // A native status refresh can repeat the terminal snapshot before
      // the cloud task drains. Schedule the last local ranges only once.
      if (snapshot.bailianRealtime && snapshot.sessionId.isNotEmpty) {
        if (snapshot.sessionId == endedCloudSession) return;
        if (!snapshot.isActiveCapture) endedCloudSession = snapshot.sessionId;
      }
      if (snapshot.isActiveCapture &&
          snapshot.sessionId.isNotEmpty &&
          _latestCapture != snapshot.sessionId) {
        _latestCapture = snapshot.sessionId;
        _automaticGapRun?.cancel();
      }
      final cloudWrites = !snapshot.recordingOnly && snapshot.bailianRealtime
          ? bailian?.observe(
              snapshot,
              onUnsavedTranscript: () {
                // A cloud failure can be in the middle of the recording.
                // Replaying only the tail cannot certify the missing prefix.
                _unsavedTranscripts[snapshot.sessionId] = (
                  start: 0,
                  end: snapshot.committedSamples,
                );
              },
            )
          : null;
      // Freeze route boundaries with their native audio event. Processing may
      // lag a subsequent handover or even the beginning of another capture.
      final windows = cloudWrites == null
          ? const <LocalWindow>[]
          : bailian!.localWindows(snapshot.sessionId);
      _runtimeTail = _runtimeTail
          .then((_) => _handleRuntime(snapshot, cloudWrites, windows))
          .catchError((Object value) {
            _setError(
              l10n.couldNotProcessARecordingEventAudio((value).toString()),
            );
          });
    }, onError: (Object value) => _setError('$value'));
    _stateSubscription = provider.states.listen((value) {
      workerState = value;
      if (_fallback != null) {
        // A full queue is retried with bounded slices. A reset with no
        // pending chunks means the recognizer lost its in-flight stream.
        if (value.status == TranscriptionWorkerStatus.failed ||
            (value.status == TranscriptionWorkerStatus.catchUpRequired &&
                value.pendingChunks == 0)) {
          _fallback!.workerFailed();
        }
      } else if ((value.status == TranscriptionWorkerStatus.failed ||
              value.status == TranscriptionWorkerStatus.catchUpRequired) &&
          activeSessionId != null) {
        catchUpRequired = true;
        _catchUpFromSample ??= math.max(
          value.lastTranscribedSample,
          _localBoundary,
        );
      }
      notifyListeners();
    });
    _partialSubscription = provider.partials.listen((value) {
      if (value.sessionId != activeSessionId ||
          _fallback?.accepts(value.startSample, value.endSample) == false) {
        return;
      }
      partial = value;
      if (_fallback != null) bailian?.updateLocalPartial(value);
      notifyListeners();
    });
    _segmentSubscription = provider.segments.listen(_commitSegment);
    final resilienceControl = _resilienceControl;
    if (resilienceControl != null) {
      _diagnosticSubscription = resilienceControl.diagnosticEvents.listen((
        event,
      ) {
        _diagnosticTail = _diagnosticTail
            .then((_) => _persistDiagnosticEvent(event))
            .catchError((Object value) {
              _setError(
                l10n.couldNotSaveATranscriptionRecoveryEvent(
                  (value).toString(),
                ),
              );
            });
      });
    }
    try {
      final warmUp = shouldWarmUpRealtime;
      if (warmUp != null && !await warmUp()) return;
      if (_disposed) return;
      await provider.initialize();
    } catch (value) {
      _setError(
        l10n.theLocalTranscriptionModelIsUnavailableRecording(
          (value).toString(),
        ),
      );
    }
  }

  Future<RecoveryTranscriptionResult> recoverSessionTranscription({
    required String sessionId,
    required String directory,
  }) async {
    if (sessionId.isEmpty || directory.isEmpty) {
      throw ArgumentError('Recovered Session id and directory are required.');
    }
    await initialize();
    if (activeSessionId != null || recoveryCatchUpInProgress) {
      throw StateError(l10n.recordingOrTranscriptionRecoveryIsAlreadyIn);
    }

    recoveryCatchUpInProgress = true;
    recoveryStatus = l10n.checkingTranscriptionProgressForTheRecoveredRecording;
    activeSessionId = sessionId;
    _beginTimeline(directory);
    notifyListeners();

    try {
      final before = List<TimelineItem>.unmodifiable(
        await _readTimeline(directory),
      );
      timeline = before;
      if (before.any(
        (item) =>
            item.type == 'session_started' &&
            item.payload['recordingOnly'] == true,
      )) {
        recoveryStatus = l10n.recordOnlyLater;
        return RecoveryTranscriptionResult(
          didCatchUp: false,
          fromSample: 0,
          toSample: 0,
          chunkCount: 0,
          transcriptCount: before.where((item) => item.isTranscript).length,
          timelineItemCount: before.length,
          recordingOnly: true,
        );
      }
      final transcriptHighWater = _lastFinalTranscriptSample(before);
      final completedHighWater = _lastRecoveryCatchUpSample(before);
      final afterSample = transcriptHighWater > completedHighWater
          ? transcriptHighWater
          : completedHighWater;
      final committed = await bridge.committedChunks(
        directory,
        afterSample: afterSample,
      );

      if (committed.isEmpty) {
        final transcriptCount = timeline
            .where((item) => item.isTranscript)
            .length;
        final needsDurableReconciliation =
            afterSample > 0 && completedHighWater < afterSample;
        if (needsDurableReconciliation) {
          await bridge.commitStage1Event(
            directory,
            type: 'asr_recovery_catchup_started',
            sampleOffset: afterSample,
            payload: {
              'fromSample': afterSample,
              'chunkCount': 0,
              'committedHighWater': afterSample,
              'reusedExistingTranscripts': true,
            },
          );
          final reconciliation = provider is TranscriptionRecoveryReconciliation
              ? provider as TranscriptionRecoveryReconciliation
              : null;
          if (reconciliation != null) {
            await reconciliation.completeRecoveredSession(
              context: TranscriptionSessionContext(
                sessionId: sessionId,
                directory: directory,
              ),
              completedHighWater: afterSample,
              finalSegmentCount: transcriptCount,
            );
          }
          await bridge.commitStage1Event(
            directory,
            type: 'asr_recovery_catchup_completed',
            sampleOffset: afterSample,
            payload: {
              'fromSample': afterSample,
              'chunkCount': 0,
              'committedHighWater': afterSample,
              'reusedExistingTranscripts': true,
            },
          );
        }
        await _finalizeTimeline(
          sessionId: sessionId,
          directory: directory,
          savedTimeline: needsDurableReconciliation ? null : before,
        );
        recoveryStatus = l10n.recoveredTranscriptionIsUpToDateThe;
        return RecoveryTranscriptionResult(
          didCatchUp: false,
          fromSample: afterSample,
          toSample: afterSample,
          chunkCount: 0,
          transcriptCount: transcriptCount,
          timelineItemCount: timeline.length,
        );
      }

      final chunks = committed.toList(growable: false);
      if (afterSample > chunks.first.startSample) {
        chunks[0] = chunks.first.sliceFrom(afterSample);
      }
      final committedHighWater = chunks.last.endSample;
      recoveryStatus = l10n.transcribing(
        (_durationLabel(afterSample)).toString(),
        (_durationLabel(committedHighWater)).toString(),
      );
      notifyListeners();

      await bridge.commitStage1Event(
        directory,
        type: 'asr_recovery_catchup_started',
        sampleOffset: afterSample,
        payload: {
          'fromSample': afterSample,
          'chunkCount': chunks.length,
          'committedHighWater': committedHighWater,
        },
      );
      await provider.startSession(
        TranscriptionSessionContext(sessionId: sessionId, directory: directory),
      );
      try {
        await provider.transcribeCommittedChunks(chunks);
        await provider.endSession();
      } finally {
        await _drainSegmentCommits();
      }
      await _diagnosticTail;
      await bridge.commitStage1Event(
        directory,
        type: 'asr_recovery_catchup_completed',
        sampleOffset: committedHighWater,
        payload: {
          'fromSample': afterSample,
          'chunkCount': chunks.length,
          'committedHighWater': committedHighWater,
        },
      );
      final missing = _unsavedTranscripts[sessionId];
      if (missing != null &&
          chunks.first.startSample <= missing.start &&
          committedHighWater >= missing.end) {
        _unsavedTranscripts.remove(sessionId);
      }
      await _finalizeTimeline(sessionId: sessionId, directory: directory);
      recoveryStatus = l10n.recoveredTranscriptionIsCompleteTheOriginalTimeline;
      return RecoveryTranscriptionResult(
        didCatchUp: true,
        fromSample: afterSample,
        toSample: committedHighWater,
        chunkCount: chunks.length,
        transcriptCount: timeline.where((item) => item.isTranscript).length,
        timelineItemCount: timeline.length,
      );
    } catch (value) {
      recoveryStatus = l10n.recoveredAudioIsSavedButTranscriptionFailed(
        (value).toString(),
      );
      _setError(recoveryStatus!);
      rethrow;
    } finally {
      activeSessionId = null;
      _startingSession = null;
      _catchUpFromSample = null;
      catchUpRequired = _segmentWriteError != null;
      recoveryCatchUpInProgress = false;
      partial = null;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> refineSavedSession({
    required String sessionId,
    required String directory,
    bool forceRebuild = false,
    PostTranscriptionRun? run,
  }) {
    final service = fullTextRefinementService;
    if (_disposed ||
        service == null ||
        sessionId.isEmpty ||
        directory.isEmpty) {
      return Future.error(
        PostTranscriptionError(PostTranscriptionIssue.unavailable),
      );
    }
    if (activeSessionId != null ||
        recoveryCatchUpInProgress ||
        faultOperationInProgress ||
        _refiningSessions.contains(sessionId)) {
      return Future.error(PostTranscriptionError(PostTranscriptionIssue.busy));
    }
    if (run != null) _postRuns[sessionId] = run;
    _refiningSessions.add(sessionId);
    notifyListeners();
    final completion = Completer<void>();
    _refinementTail = _refinementTail.then((_) async {
      try {
        if (_disposed) {
          throw PostTranscriptionError(PostTranscriptionIssue.unavailable);
        }
        _runningRefinementSession = sessionId;
        fullTextRefinementError = null;
        notifyListeners();
        run?.checkCancelled();
        final chunks = await bridge.committedChunks(directory);
        final sources = await _readTimeline(directory);
        final gap = run?.gap;
        final gapIndex = gap == null ? null : TranscriptionGapIndex(sources);
        if (gap != null && gapIndex!.fills.containsKey(gap)) {
          completion.complete();
          return;
        }
        final retryWholeRecording =
            run != null && gap == null && hasIncompleteTranscript(sessionId);
        final request = FullTextRefinementRequest(
          sessionId: sessionId,
          directory: directory,
          chunks: List.unmodifiable(chunks),
          timeline: List.unmodifiable(sources),
          forceRebuild: forceRebuild || retryWholeRecording,
          run: run,
        );
        final document = await service.refine(request);
        if (gap != null) {
          run!.checkCancelled();
          await commitGapRepair(
            store: bridge,
            request: request,
            document: document,
            current: await _readTimeline(directory),
          );
        }
        if (retryWholeRecording &&
            document.sessionId == sessionId &&
            document.fullText.trim().isNotEmpty) {
          _unsavedTranscripts.remove(sessionId);
        }
        _textChanged(sessionId);
        completion.complete();
      } catch (error, stack) {
        fullTextRefinementError = error;
        completion.completeError(error, stack);
      } finally {
        _runningRefinementSession = null;
        _postRuns.remove(sessionId);
        _refiningSessions.remove(sessionId);
        if (!_disposed) notifyListeners();
      }
    });
    return completion.future;
  }

  void _beginTimeline(String directory) {
    _timelineReadGeneration++;
    _segmentWriteError = null;
    catchUpRequired = false;
    _catchUpFromSample = null;
    activeDirectory = directory;
    timeline = const [];
    partial = null;
    error = null;
    _timelineReadError = null;
  }

  Future<void> refreshTimeline([String? directory]) async {
    final path = directory ?? activeDirectory;
    if (path == null || path.isEmpty) return;
    if (activeDirectory != null && path != activeDirectory) return;
    await _refreshTimeline(path);
  }

  Future<List<TimelineItem>?> _refreshTimeline(String path) async {
    final generation = ++_timelineReadGeneration;
    try {
      final items = List<TimelineItem>.unmodifiable(await _readTimeline(path));
      if (_disposed || generation != _timelineReadGeneration) return null;
      timeline = items;
      if (identical(error, _timelineReadError)) error = null;
      _timelineReadError = null;
      notifyListeners();
      return items;
    } catch (value) {
      if (!_disposed && generation == _timelineReadGeneration) {
        final message = '${l10n.couldNotReadTheOriginalTimeline}$value';
        _timelineReadError = message;
        _setError(message);
      }
      return null;
    }
  }

  Future<List<TimelineItem>> _readTimeline(String directory) async {
    Object? lastError;
    for (var attempt = 0; attempt < _timelineReadAttempts; attempt += 1) {
      try {
        return await (bailian?.readTimeline(directory) ??
            bridge.timeline(directory));
      } catch (value) {
        lastError = value;
        if (!_isDatabaseBusy(value) || attempt == _timelineReadAttempts - 1) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 80 * (attempt + 1)));
      }
    }
    throw StateError(l10n.couldNotReadTheTimeline((lastError).toString()));
  }

  bool _isDatabaseBusy(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('database is locked') ||
        message.contains('database is busy');
  }

  Future<bool> _prepareFallback(String sessionId, String directory) {
    final result = _runtimeTail.then((_) async {
      bool eligible() =>
          !_disposed &&
          !recoveryCatchUpInProgress &&
          (activeSessionId == null || _latestCapture == sessionId) &&
          bailian!.isAuthorized(sessionId) &&
          bailian!.status != BailianStatus.paused &&
          bailian!.status != BailianStatus.live;
      if (!eligible() || sessionId.isEmpty || directory.isEmpty) return false;
      // The authorized start reply can precede the first audio event.
      if (activeSessionId == null) {
        _automaticGapRun?.cancel();
        _latestCapture = activeSessionId = sessionId;
        _beginTimeline(directory);
      }
      if (activeSessionId != sessionId ||
          activeDirectory != directory ||
          _segmentWriteError != null) {
        return false;
      }
      // Validate the selected model even if a previous stream reported ready.
      if (await shouldWarmUpRealtime?.call() == false || !eligible()) {
        return false;
      }
      final fallback = _fallback ??= _FallbackTranscription(
        this,
        sessionId,
        directory,
      );
      if (!await fallback.prepare()) return false;
      if (eligible()) return true;
      await fallback.cancelUnused();
      return false;
    });
    // Report a failed preparation to Bailian without breaking subsequent
    // native events on the same runtime queue.
    _runtimeTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _handleRuntime(
    CaptureSnapshot snapshot,
    Future<void>? cloudWrites,
    List<LocalWindow> windows,
  ) async {
    if (_disposed || snapshot.sessionId.isEmpty || snapshot.directory.isEmpty) {
      return;
    }
    // A late stop or chunk must not finish another recorder or recovery.
    if (recoveryCatchUpInProgress ||
        (activeSessionId != null &&
            (activeSessionId != snapshot.sessionId ||
                activeDirectory != snapshot.directory))) {
      return;
    }
    if (activeSessionId == null) {
      if (!snapshot.isActiveCapture &&
          snapshot.committedChunk == null &&
          windows.isEmpty) {
        return;
      }
      if (activeDirectory != snapshot.directory) {
        _beginTimeline(snapshot.directory);
      }
    }

    if (snapshot.recordingOnly) {
      if (snapshot.isActiveCapture) {
        activeSessionId = snapshot.sessionId;
      } else if (activeSessionId == snapshot.sessionId) {
        activeSessionId = null;
        partial = null;
        notifyListeners();
      }
      return;
    }
    if (snapshot.bailianRealtime &&
        (snapshot.localFromSample == null || windows.isNotEmpty)) {
      if (snapshot.isActiveCapture || windows.isNotEmpty) {
        activeSessionId = snapshot.sessionId;
      }
      if (activeSessionId != snapshot.sessionId) return;
      // A fast reconnect can leave a closed local range even though the
      // cloud never handed live capture to a local worker.
      if (windows.isNotEmpty) {
        _fallback ??= _FallbackTranscription(
          this,
          snapshot.sessionId,
          snapshot.directory,
        );
      }
      final fallback = _fallback;
      await fallback?.handle(snapshot, windows);
      if (!snapshot.isActiveCapture) {
        try {
          await cloudWrites;
          await _finalizeTimeline(
            sessionId: snapshot.sessionId,
            directory: snapshot.directory,
            capture: snapshot,
            automaticTail: fallback?.tailStart,
          );
        } finally {
          _fallback = null;
          activeSessionId = null;
          partial = null;
          notifyListeners();
        }
      }
      return;
    }

    // An explicit selection can preempt a pending automatic takeover.
    if (_fallback != null) {
      await _fallback!.cancelUnused();
      _fallback = null;
    }
    final keepsLiveSession = const {
      'recording',
      'pausing',
      'paused',
      'resuming',
      'interrupted',
    }.contains(snapshot.state);
    if (keepsLiveSession && snapshot.sessionId.isNotEmpty) {
      await _ensureSession(snapshot);
    }

    final committedChunk = snapshot.committedChunk;
    final boundary = snapshot.localFromSample ?? 0;
    if (committedChunk != null && committedChunk.endSample > boundary) {
      final chunk = committedChunk.sliceFrom(boundary);
      if (_localWorkerSession != chunk.sessionId) {
        await _ensureSession(snapshot);
      }
      if (_catchUpFromSample == null) {
        final result = provider.tryEnqueue(chunk);
        if (result != EnqueueResult.accepted) {
          _catchUpFromSample = chunk.startSample;
          catchUpRequired = true;
          notifyListeners();
        }
      } else {
        catchUpRequired = true;
        notifyListeners();
      }
    }

    final reachedTerminalState =
        snapshot.state == 'completed' ||
        snapshot.state == 'completed_with_gaps';
    if (reachedTerminalState && activeSessionId != null) {
      try {
        try {
          await cloudWrites;
          await _normalizeInjectedFaultsBeforeStop();
          await provider.endSession();
        } finally {
          await _drainSegmentCommits();
        }
        await _runCatchUpIfNeeded(snapshot);
        await _diagnosticTail;
        await _finalizeTimeline(
          sessionId: snapshot.sessionId,
          directory: snapshot.directory,
          capture: snapshot,
        );
      } catch (value) {
        _setError(
          l10n.couldNotFinishTranscriptionAudioHasBeen((value).toString()),
        );
      } finally {
        activeSessionId = null;
        _startingSession = null;
        _localWorkerSession = null;
        _localBoundary = 0;
        _catchUpFromSample = null;
        partial = null;
        faultOperationInProgress = false;
        notifyListeners();
      }
    }
  }

  Future<void> _ensureSession(CaptureSnapshot snapshot) async {
    if (_localWorkerSession == snapshot.sessionId) return;
    final existing = _startingSession;
    if (existing != null) return existing;
    final future = () async {
      try {
        // A recreated Flutter engine can attach to Android's still-running
        // foreground recorder. Resume from persisted text, never skip audio
        // committed while no Dart consumer was attached.
        final rejoining =
            activeSessionId != snapshot.sessionId &&
            snapshot.committedMs > 0 &&
            snapshot.event == null &&
            snapshot.committedChunk == null;
        final previous = rejoining
            ? await _readTimeline(snapshot.directory)
            : <TimelineItem>[];
        final transcriptEnd = _lastFinalTranscriptSample(previous);
        final reconciledEnd = _lastRecoveryCatchUpSample(previous);
        await provider.startSession(
          TranscriptionSessionContext(
            sessionId: snapshot.sessionId,
            directory: snapshot.directory,
          ),
        );
        _localWorkerSession = snapshot.sessionId;
        _localBoundary = snapshot.localFromSample ?? 0;
        activeSessionId = snapshot.sessionId;
        activeDirectory = snapshot.directory;
        timeline = previous;
        partial = null;
        catchUpRequired = rejoining;
        _catchUpFromSample = rejoining
            ? math.max(_localBoundary, math.max(transcriptEnd, reconciledEnd))
            : null;
        faultStatus = null;
        error = null;
        notifyListeners();
      } catch (value) {
        catchUpRequired = true;
        _setError(
          l10n.liveTranscriptionDidNotStartRecordingAnd((value).toString()),
        );
      }
    }();
    _startingSession = future;
    await future;
    if (_localWorkerSession == null) _startingSession = null;
  }

  Future<void> _runCatchUpIfNeeded(CaptureSnapshot snapshot) async {
    final pendingSample = _catchUpFromSample;
    if (pendingSample == null) {
      catchUpRequired = false;
      return;
    }
    final afterSample = math.max(pendingSample, _localBoundary);
    final committed = await bridge.committedChunks(
      snapshot.directory,
      afterSample: afterSample,
    );
    if (committed.isEmpty) {
      catchUpRequired = false;
      return;
    }
    final chunks = committed.toList(growable: false);
    if (afterSample > chunks.first.startSample) {
      chunks[0] = chunks.first.sliceFrom(afterSample);
    }
    await bridge.commitStage1Event(
      snapshot.directory,
      type: 'asr_catchup_started',
      sampleOffset: afterSample,
      payload: {
        'chunkCount': chunks.length,
        'committedHighWater': chunks.last.endSample,
      },
    );
    await provider.startSession(
      TranscriptionSessionContext(
        sessionId: snapshot.sessionId,
        directory: snapshot.directory,
      ),
    );
    try {
      await provider.transcribeCommittedChunks(chunks);
      await provider.endSession();
    } finally {
      await _drainSegmentCommits();
    }
    await bridge.commitStage1Event(
      snapshot.directory,
      type: 'asr_catchup_completed',
      sampleOffset: chunks.last.endSample,
      payload: {
        'fromSample': afterSample,
        'chunkCount': chunks.length,
        'committedHighWater': chunks.last.endSample,
      },
    );
    catchUpRequired = false;
  }

  Future<void> injectWorkerCrashForTest() => _runWorkerReplacementFault(
    runningMessage: l10n.restartingTheTranscriptionWorker,
    completedMessage: l10n.theWorkerHasRestartedKeepRecordingMissing,
    action: (control) => control.terminateWorkerForTest(),
  );

  Future<void> injectMissingModelForTest() => _runWorkerReplacementFault(
    runningMessage: l10n.restartingTheWorkerWithAMissingModel,
    completedMessage: l10n.theModelIsMissingRecordingContinuesRestore,
    action: (control) => control.restartWithMissingModelForTest(),
  );

  Future<void> restoreModelForTest() => _runFaultOperation(
    runningMessage: l10n.restoringTheModelAndRestartingTheWorker,
    completedMessage: l10n.theModelIsRestoredMissingTextWill,
    action: (control) => control.restoreModelForTest(),
  );

  Future<void> toggleForcedOverflowForTest() {
    final nextDelay = forcedProcessingDelayMs == 0 ? 2500 : 0;
    return _runFaultOperation(
      runningMessage: nextDelay == 0
          ? l10n.restoringNormalTranscriptionSpeed
          : l10n.enablingForcedDelay,
      completedMessage: nextDelay == 0
          ? l10n.normalTranscriptionSpeedRestored
          : l10n.eachChunkIsDelayedBySecondsKeep,
      action: (control) => control.setProcessingDelayForTest(nextDelay),
    );
  }

  Future<void> _runFaultOperation({
    required String runningMessage,
    required String completedMessage,
    required Future<void> Function(TranscriptionResilienceControl control)
    action,
  }) async {
    final control = _resilienceControl;
    if (!faultControlsAvailable || control == null) {
      throw UnsupportedError(
        'ASR fault injection is available only in Profile tests.',
      );
    }
    if (activeSessionId == null) {
      throw StateError(l10n.startRecordingBeforeInjectingATranscriptionFault);
    }
    if (faultOperationInProgress) return;
    faultOperationInProgress = true;
    faultStatus = runningMessage;
    error = null;
    notifyListeners();
    try {
      await action(control);
      faultStatus = completedMessage;
    } catch (value) {
      faultStatus = l10n.faultInjectionFailed((value).toString());
      _setError(faultStatus!);
      rethrow;
    } finally {
      faultOperationInProgress = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _runWorkerReplacementFault({
    required String runningMessage,
    required String completedMessage,
    required Future<void> Function(TranscriptionResilienceControl control)
    action,
  }) async {
    final existingCatchUpFromSample = _catchUpFromSample;
    await _runFaultOperation(
      runningMessage: runningMessage,
      completedMessage: completedMessage,
      action: action,
    );
    if (existingCatchUpFromSample == null && activeSessionId != null) {
      // The Worker drains commands already queued before the two-phase native
      // release. Start catch-up at the final acknowledged boundary, not at the
      // earlier UI fault-request snapshot, or that last Chunk is decoded twice.
      _catchUpFromSample = _resilienceControl!.lastTranscribedSample;
      catchUpRequired = true;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _normalizeInjectedFaultsBeforeStop() async {
    final control = _resilienceControl;
    if (control == null) return;
    if (control.forcedProcessingDelayMs != 0) {
      await control.setProcessingDelayForTest(0);
    }
    if (control.modelFaultActive) {
      await control.restoreModelForTest();
    }
  }

  Future<void> _finalizeTimeline({
    required String sessionId,
    required String directory,
    List<TimelineItem>? savedTimeline,
    CaptureSnapshot? capture,
    int? automaticTail,
  }) async {
    // Only a successful read for this session may seed an automatic job.
    // A locked database leaves the original audio available for a later retry.
    final sourceTimeline = savedTimeline ?? await _refreshTimeline(directory);
    if (_disposed ||
        sourceTimeline == null ||
        activeSessionId != sessionId ||
        activeDirectory != directory) {
      return;
    }
    final service = fullTextRefinementService;
    if (service == null ||
        directory.isEmpty ||
        _refiningSessions.contains(sessionId)) {
      return;
    }
    final localFrom = automaticTail ?? capture?.localFromSample;
    final cloud =
        capture?.bailianRealtime ??
        sourceTimeline.any(
          (item) => item.isBailianFinal || item.type == cloudGapEventType,
        );
    // No live text (e.g. a silent session) is not a reason to transcribe
    // cloud audio again. Only a new, completed capture may auto-fill gaps.
    final repair =
        cloud &&
        capture?.state == 'completed' &&
        (capture?.cloudStoppedAtSample == null || localFrom != null);
    final gaps = repair
        ? automaticGapRepairs(sourceTimeline, cloudEnd: localFrom)
        : const <GapRange>[];
    if (cloud && localFrom == null && gaps.isEmpty) return;
    try {
      final chunks = await bridge.committedChunks(directory);
      if (chunks.isEmpty) return;
      if (chunks.any(
        (c) => c.sessionId != sessionId || c.directory != directory,
      )) {
        throw PostTranscriptionError(PostTranscriptionIssue.incompleteAudio);
      }
      final idleControl = provider is TranscriptionIdleResourceControl
          ? provider as TranscriptionIdleResourceControl
          : null;
      // Still on the runtime queue: it is safe to release the ended ASR worker.
      // Never release it later inside the refinement queue, where a new live
      // recording may already be using the provider.
      await idleControl?.releaseIdleResources();
      final request = FullTextRefinementRequest(
        sessionId: sessionId,
        directory: directory,
        chunks: List.unmodifiable(chunks),
        timeline: sourceTimeline,
        localFromSample: localFrom,
      );
      final localStart = request.automaticLocalStart;
      final refine =
          !cloud || (localStart != null && localStart < chunks.last.endSample);
      if (!refine && gaps.isEmpty) return;
      _refiningSessions.add(sessionId);
      _refinementTail = _refinementTail.then((_) async {
        try {
          if (_disposed) return;
          _runningRefinementSession = sessionId;
          fullTextRefinementError = null;
          if (gaps.isNotEmpty && _latestCapture == sessionId) {
            await _repairCloudGaps(request, gaps, service);
          }
          if (refine && !_disposed) {
            if (gapActivity.running(sessionId)) gapActivity.finish();
            fullTextRefinementStatus =
                l10n.refiningTheTranscriptLocallyWithSensevoice;
            notifyListeners();
            await service.refine(request);
            _textChanged(sessionId);
            fullTextRefinementStatus = l10n.sensevoiceRefinementIsComplete;
          }
        } catch (error) {
          fullTextRefinementError = error;
          fullTextRefinementStatus =
              l10n.refinementIsNotCompleteTheOriginalTimeline;
        } finally {
          _runningRefinementSession = null;
          _refiningSessions.remove(sessionId);
          if (!_disposed) {
            if (gapActivity.running(sessionId)) gapActivity.finish();
            notifyListeners();
          }
        }
      });
    } catch (error) {
      fullTextRefinementError = error;
      fullTextRefinementStatus =
          l10n.refinementIsNotCompleteTheOriginalTimeline;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _repairCloudGaps(
    FullTextRefinementRequest source,
    List<GapRange> gaps,
    FullTextRefinementService service,
  ) async {
    final id = source.sessionId;
    for (final gap in gaps) {
      if (_disposed || _latestCapture != id) break;
      final run = PostTranscriptionRun.forGap(
        PostLanguage.auto,
        gap.start,
        gap.end,
      );
      _automaticGapRun = run;
      _postRuns[id] = run;
      fullTextRefinementStatus = l10n.gapTranscribing;
      gapActivity.start(id);
      notifyListeners();
      try {
        // A previous repair may already cover part of an overlapping event.
        final sources = await _readTimeline(source.directory);
        run.checkCancelled();
        final index = TranscriptionGapIndex(sources);
        if (!index.originals.containsKey(gap) ||
            index.fills.containsKey(gap) ||
            index.uncovered(gap, sources).isEmpty) {
          continue;
        }
        final request = FullTextRefinementRequest(
          sessionId: id,
          directory: source.directory,
          chunks: source.chunks,
          timeline: sources,
          run: run,
        );
        final document = await service.refine(request);
        run.checkCancelled();
        final changed = await commitGapRepair(
          store: bridge,
          request: request,
          document: document,
          current: await _readTimeline(source.directory),
        );
        if (changed) _textChanged(id);
      } on PostTranscriptionCancelled {
        break;
      } on PostTranscriptionError catch (error) {
        gapActivity.failed(gap, error.issue);
        if (error.issue != PostTranscriptionIssue.noGapSpeech) break;
      } catch (_) {
        // The original gap stays pending, including after a failed disk write.
        gapActivity.failed(gap, PostTranscriptionIssue.unavailable);
        break;
      } finally {
        _automaticGapRun = null;
        _postRuns.remove(id);
        fullTextRefinementStatus = null;
      }
    }
  }

  Future<void> _persistDiagnosticEvent(
    TranscriptionDiagnosticEvent event,
  ) async {
    final directory = activeDirectory;
    if (directory == null || directory.isEmpty) return;
    await bridge.commitStage1Event(
      directory,
      type: event.type,
      sampleOffset: event.sampleOffset,
      payload: event.payload,
    );
  }

  void _commitSegment(TranscriptSegment segment) {
    if (segment.sessionId != activeSessionId ||
        segment.directory != activeDirectory ||
        _fallback?.accepts(segment.startSample, segment.endSample) == false ||
        _segmentWriteError != null) {
      return;
    }
    // Live, stop-time and recovery writes all feed the same durable cursor.
    // Never persist a later final beyond a failed one, even if already queued.
    _segmentWrites = _segmentWrites.then((_) async {
      if (_segmentWriteError != null) return;
      try {
        await bridge.commitTranscriptSegment(segment);
        _fallback?.writtenThrough = segment.endSample;
        if (_fallback != null && !_disposed) bailian?.localFinal(segment);
      } catch (error) {
        _segmentWriteError = error;
        _unsavedTranscripts[segment.sessionId] = (
          start: segment.startSample,
          end: segment.endSample,
        );
        if (_fallback != null) {
          _fallback!.workerFailed();
        } else {
          _catchUpFromSample = math.min(
            _catchUpFromSample ?? segment.startSample,
            segment.startSample,
          );
          catchUpRequired = true;
        }
        _setError(l10n.couldNotSaveATranscriptSegmentAudio(error.toString()));
        return;
      }
      if (!recoveryCatchUpInProgress && !catchUpRequired && !_disposed) {
        unawaited(refreshTimeline(segment.directory));
      }
    });
  }

  Future<void> _drainSegmentCommits() async {
    // The final stream notification can still be queued when the worker ends.
    // A silent suffix has no writes and can advance after a successful decode.
    Future<void> tail;
    do {
      await Future<void>.delayed(Duration.zero);
      tail = _segmentWrites;
      await tail;
    } while (!identical(tail, _segmentWrites));
    if (_segmentWriteError case final failure?) throw failure;
  }

  int _lastFinalTranscriptSample(List<TimelineItem> items) {
    var result = 0;
    for (final item in items) {
      if (item.isTranscript && item.endSample > result) {
        result = item.endSample;
      }
    }
    return result;
  }

  int _lastRecoveryCatchUpSample(List<TimelineItem> items) {
    var result = 0;
    for (final item in items) {
      if (item.type == 'asr_recovery_catchup_completed' &&
          item.sampleOffset > result) {
        result = item.sampleOffset;
      }
    }
    return result;
  }

  void _setError(String value) {
    error = value;
    if (!_disposed) notifyListeners();
  }

  @visibleForTesting
  Future<void> drainRuntimeEvents() => _runtimeTail;

  @visibleForTesting
  Future<void> drainRefinements() => _refinementTail;

  @visibleForTesting
  Future<void> drainDiagnosticEvents() => _diagnosticTail;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _automaticGapRun?.cancel();
    gapActivity.dispose();
    unawaited(_runtimeSubscription?.cancel());
    unawaited(_stateSubscription?.cancel());
    unawaited(_partialSubscription?.cancel());
    unawaited(_segmentSubscription?.cancel());
    unawaited(_diagnosticSubscription?.cancel());
    bailian?.dispose();
    unawaited(provider.dispose());
    super.dispose();
  }
}

class RecoveryTranscriptionResult {
  const RecoveryTranscriptionResult({
    required this.didCatchUp,
    this.recordingOnly = false,
    required this.fromSample,
    required this.toSample,
    required this.chunkCount,
    required this.transcriptCount,
    required this.timelineItemCount,
  });

  final bool didCatchUp;
  final bool recordingOnly;
  final int fromSample;
  final int toSample;
  final int chunkCount;
  final int transcriptCount;
  final int timelineItemCount;

  String get summary => recordingOnly
      ? l10n.recordOnlyLater
      : didCatchUp
      ? l10n.transcribedChunks(
          (_durationLabel(fromSample)).toString(),
          (_durationLabel(toSample)).toString(),
          (chunkCount).toString(),
        )
      : l10n.transcriptionIsUpToDate;
}

String _durationLabel(int sample) {
  final duration = Duration(milliseconds: sample * 1000 ~/ 16000);
  final hours = duration.inHours.toString().padLeft(2, '0');
  final minutes = (duration.inMinutes % 60).toString().padLeft(2, '0');
  final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
  return '$hours:$minutes:$seconds';
}
