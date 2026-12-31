import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../core/asr/bailian_recording.dart';
import '../core/asr/bailian_settings.dart';
import '../core/capture/capture_gateway.dart';
import '../core/session/recording_title_origins.dart';
import '../core/session/session_experience_gateway.dart';
import '../core/session/session_repository.dart';
import '../core/system/product_system_gateway.dart';
import '../domain/session/capture_snapshot.dart';
import '../domain/session/recovery.dart';
import '../domain/session/session_summary.dart';
import '../domain/timeline/timeline_item.dart';
import 'product_formatters.dart';

class SessionDeletionResult {
  const SessionDeletionResult({
    required this.deletedIds,
    required this.remainingIds,
    this.refreshError,
    this.deletionError,
  });

  final Set<String> deletedIds;
  final Set<String> remainingIds;
  final Object? refreshError;
  final Object? deletionError;
}

enum CaptureAction { camera, thought, bookmark }

class AppCoordinator extends ChangeNotifier with WidgetsBindingObserver {
  AppCoordinator({
    required this.captureGateway,
    required this.sessionRepository,
    required this.systemGateway,
    this.modelOperationActive,
    this.bailian,
    this.modelOperationChanges,
  });

  final BailianRecording? bailian;
  final CaptureGateway captureGateway;
  final SessionRepository sessionRepository;
  late final _titles = RecordingTitleOrigins(
    persistent: sessionRepository is NativeSessionRepository,
  );
  final ProductSystemGateway systemGateway;
  final bool Function()? modelOperationActive;
  final Listenable? modelOperationChanges;

  StreamSubscription<CaptureSnapshot>? _captureSubscription;
  StreamSubscription<List<SessionSummary>>? _sessionSubscription;
  bool _initialized = false;
  bool _loading = true;
  bool _busy = false;
  Object? _error;
  CaptureSnapshot _snapshot = CaptureSnapshot.idle();
  CaptureSnapshot get _capture => _snapshot;
  set _capture(CaptureSnapshot value) {
    if (_snapshot.sessionId != value.sessionId ||
        _snapshot.directory != value.directory) {
      _captureTimeline = const [];
      _timelineError = null;
      _pendingActions = {};
      _timelineRefreshTail = Future<void>.value();
      _queuedTimelineRefresh = null;
    }
    _snapshot = value;
  }

  List<SessionSummary> _sessions = const [];
  List<RecoveryCandidate> _recoveryCandidates = const [];
  StorageOverview _storage = const StorageOverview.empty();
  Future<Object?> _inventoryRead = Future.value();
  bool _hasSessionList = false;
  bool _hasStorageOverview = false;
  Object? _sessionsError;
  Object? _storageError;
  ProductSystemOverview _system = const ProductSystemOverview.empty();
  Object? _systemError;
  Future<void> _systemReadTail = Future<void>.value();
  List<TimelineItem> _captureTimeline = const [];
  Object? _timelineError;
  Set<CaptureAction> _pendingActions = {};
  String? _backgroundExitAcknowledgedSessionId;
  bool _cameraPurposeExplained = false;
  Future<void> _timelineRefreshTail = Future<void>.value();
  Future<void>? _queuedTimelineRefresh;

  bool get isLoading => _loading;
  bool get isBusy => _busy;
  Object? get error => _error;
  CaptureSnapshot get capture => _capture;
  List<SessionSummary> get sessions => _sessions;
  List<RecoveryCandidate> get recoveryCandidates {
    if (!hasActiveCapture) return _recoveryCandidates;
    return _recoveryCandidates
        .where(
          (candidate) =>
              (_capture.sessionId.isEmpty ||
                  candidate.sessionId != _capture.sessionId) &&
              (_capture.directory.isEmpty ||
                  candidate.directory != _capture.directory),
        )
        .toList(growable: false);
  }

  StorageOverview get storage => _storage;
  bool get hasSessionList => _hasSessionList;
  bool get hasStorageOverview => _hasStorageOverview;
  Object? get sessionsError => _sessionsError;
  Object? get storageError => _storageError;
  ProductSystemOverview get system => _system;
  Object? get systemError => _systemError;
  List<TimelineItem> get captureTimeline => _captureTimeline;
  Object? get timelineError => _timelineError;
  bool get isCaptureActionBusy => _pendingActions.isNotEmpty;
  bool isPending(CaptureAction action) => _pendingActions.contains(action);
  bool get _acceptsAnnotations =>
      !_disposed &&
      !_busy &&
      const {'recording', 'paused'}.contains(_capture.state);

  // The camera and note editor both own the foreground. A highlight needs
  // neither and must reach the native writer at the moment it is tapped.
  bool canStartCaptureAction(CaptureAction action) =>
      _acceptsAnnotations &&
      (action == CaptureAction.bookmark
          ? !isPending(CaptureAction.bookmark)
          : !isPending(CaptureAction.camera) &&
                !isPending(CaptureAction.thought));
  bool get cameraPurposeExplained => _cameraPurposeExplained;
  bool get needsBackgroundExitConfirmation =>
      _capture.sessionId.isNotEmpty &&
      _backgroundExitAcknowledgedSessionId != _capture.sessionId;

  bool _disposed = false;
  bool get isDisposed => _disposed;

  bool get hasActiveCapture =>
      _capture.isActiveCapture || _capture.isTransitioning;
  bool get isModelOperationActive => modelOperationActive?.call() ?? false;

  SessionSummary? get activeSession {
    final sessionId = _capture.sessionId;
    if (sessionId.isEmpty) return null;
    for (final session in _sessions) {
      if (session.sessionId == sessionId) return session;
    }
    return null;
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    bailian?.addListener(notifyListeners);
    modelOperationChanges?.addListener(notifyListeners);
    WidgetsBinding.instance.addObserver(this);
    _captureSubscription = captureGateway.events.listen(
      _handleCaptureEvent,
      onError: _handleBackgroundError,
    );
    _sessionSubscription = sessionRepository.watchSessions().listen(
      (sessions) {
        _sessions = sessions;
        _hasSessionList = true;
        _sessionsError = null;
        notifyListeners();
      },
      onError: (Object error, StackTrace stack) {
        _sessionsError = error;
        _handleBackgroundError(error, stack);
      },
    );
    await refresh();
  }

  Future<void> refresh() async {
    final inventory = _refreshInventory();
    Object? refreshError;
    try {
      await refreshSystemOverview();
    } catch (_) {
      // A retry on the permissions page can resolve this while inventory loads.
    }
    refreshError = await inventory;
    try {
      final before = _capture;
      final snapshot = await captureGateway.snapshot();
      if (identical(before, _capture)) _capture = snapshot;
      await refreshCaptureTimeline();
    } catch (error) {
      refreshError ??= error;
    }
    try {
      _recoveryCandidates = await captureGateway.scanRecovery();
    } catch (error) {
      refreshError ??= error;
    } finally {
      _error = refreshError ?? _systemError;
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> refreshSessions() async {
    _error = await _refreshInventory();
    notifyListeners();
  }

  // A pre-deletion read must finish before a post-deletion refresh can publish.
  Future<Object?> _refreshInventory() =>
      _inventoryRead = _inventoryRead.then((_) => _loadInventory());

  Future<Object?> _loadInventory() async {
    try {
      _sessions = await sessionRepository.listSessions();
      _hasSessionList = true;
      _sessionsError = null;
    } catch (error) {
      _sessionsError = error;
    }
    try {
      _storage = await sessionRepository.storageOverview();
      _hasStorageOverview = true;
      _storageError = null;
    } catch (error) {
      _storageError = error;
    }
    return _sessionsError ?? _storageError;
  }

  Future<CaptureSnapshot> startRecording(
    String? title, {
    BailianConnection? confirmedConnection,
    bool recordingOnly = false,
  }) async {
    if (recordingOnly && confirmedConnection != null) {
      throw ArgumentError('A recording-only session cannot stream to Bailian.');
    }
    void checkTarget() {
      if (confirmedConnection != null &&
          bailian?.settings.isConfirmedTarget(confirmedConnection) != true) {
        throw const BailianConfirmationChanged();
      }
    }

    checkTarget();
    if (isModelOperationActive) {
      throw StateError(l10n.aLocalModelTaskIsRunningWait);
    }
    if (_busy || hasActiveCapture) return _capture;
    _busy = true;
    notifyListeners();
    try {
      await _requirePermission(ProductPermission.microphone);
      checkTarget();
      _captureTimeline = const [];
      _timelineError = null;
      final generated = title == null
          ? defaultSessionTitle(DateTime.now())
          : null;
      _capture = await captureGateway.start(
        title: title ?? generated!,
        bailianRealtime: confirmedConnection != null,
        recordingOnly: recordingOnly,
      );
      if (confirmedConnection != null) {
        await bailian!.authorizeNewRecording(
          _capture,
          confirmedConnection: confirmedConnection,
        );
        if (_capture.bailianRealtime &&
            _capture.canStop &&
            !bailian!.isAuthorized(_capture.sessionId)) {
          // The device may have finished starting after the connection changed.
          // Keep the recording, with its cloud route closed.
          await bailian!.stopCloudAudio(_capture, useLocal: false);
        }
      }
      try {
        await _titles.remember(_capture.directory, generated);
      } on Exception {
        // Title metadata must never interrupt an active recording.
      }
      await refreshCaptureTimeline();
      await refreshSessions();
      return _capture;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<CaptureSnapshot> _suspendCapture(
    Future<CaptureSnapshot> Function() action, {
    int? stopAtUs,
  }) async {
    final cloud = _capture.bailianRealtime ? bailian : null;
    if (cloud == null) return action();
    if (stopAtUs != null && _capture.state == 'recording') {
      cloud.beginStop(_capture.sessionId, stopAtUs);
    } else {
      cloud.suspend(_capture.sessionId);
    }
    try {
      return await action();
    } catch (_) {
      cloud.restoreAfterFailedAction(await captureGateway.snapshot());
      rethrow;
    }
  }

  Future<CaptureSnapshot> stopRecording() async {
    if (_busy || isCaptureActionBusy || !_capture.canStop) return _capture;
    final stopAtUs = DateTime.now().microsecondsSinceEpoch;
    _busy = true;
    _error = null;
    try {
      // Seal the stream and dispatch native stop before any UI listeners run.
      final stopping = _suspendCapture(captureGateway.stop, stopAtUs: stopAtUs);
      notifyListeners();
      _capture = await stopping;
      await refreshCaptureTimeline();
      await _refreshRecoveryCandidates();
      await refreshSessions();
      return _capture;
    } catch (error) {
      _error = error;
      rethrow;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<CaptureSnapshot> pauseRecording() async {
    if (_busy || isCaptureActionBusy || !_capture.canPause) return _capture;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      _capture = await _suspendCapture(captureGateway.pause);
      await refreshCaptureTimeline();
      await refreshSessions();
      return _capture;
    } catch (error) {
      _error = error;
      rethrow;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<CaptureSnapshot> resumeRecording() async {
    if (_busy || isCaptureActionBusy || !_capture.canResume) return _capture;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      _capture = await captureGateway.resume();
      await refreshCaptureTimeline();
      await refreshSessions();
      return _capture;
    } catch (error) {
      _error = error;
      rethrow;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<RecoveryOutcome> recoverSession(RecoveryCandidate candidate) async {
    if (isModelOperationActive) {
      throw StateError(l10n.aModelIsDownloadingVerifyingInstallingOr);
    }
    if (_busy) throw StateError(l10n.anotherOperationIsInProgress);
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      final currentCandidates = await captureGateway.scanRecovery();
      _recoveryCandidates = currentCandidates;
      final isStillRecoverable = recoveryCandidates.any(
        (current) =>
            current.sessionId == candidate.sessionId &&
            current.directory == candidate.directory,
      );
      if (!isStillRecoverable) {
        throw StateError(l10n.thisRecordingHasEndedOrItsRecovery);
      }
      final outcome = await captureGateway.recover(candidate.directory);
      _recoveryCandidates = await captureGateway.scanRecovery();
      await refreshSessions();
      return outcome;
    } catch (error) {
      _error = error;
      rethrow;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> applySummaryTitle(
    SessionSummary original,
    String requestedTitle,
    String suggestion,
  ) async {
    if (isDisposed ||
        original.isAudioImport ||
        original.importedFromSessionId.isNotEmpty) {
      return;
    }
    final current = await sessionRepository.getSession(original.sessionId);
    if (isDisposed ||
        current.sessionId != original.sessionId ||
        current.directory != original.directory ||
        !current.startedAt.isAtSameMomentAs(original.startedAt) ||
        current.title != requestedTitle ||
        current.title == suggestion) {
      return;
    }
    // Read the marker last. While loading the record, the user could have
    // explicitly chosen a title identical to the original date.
    final origin = await _titles.read(current.directory);
    final generated = origin == null
        ? isDefaultSessionTitle(requestedTitle, current.startedAt)
        : origin != RecordingTitleOrigins.manual && origin == requestedTitle;
    if (isDisposed || !generated) return;
    await _rename(current, suggestion, manual: false);
  }

  Future<SessionSummary> renameSession(SessionSummary session, String title) =>
      _rename(session, title, manual: true);

  Future<SessionSummary> _rename(
    SessionSummary session,
    String title, {
    required bool manual,
  }) async {
    if (_busy ||
        session.status.isActive ||
        session.status == SessionStatus.recovering) {
      throw StateError(l10n.thisRecordingCannotBeRenamedInIts);
    }
    _busy = true;
    notifyListeners();
    try {
      if (manual) await _titles.remember(session.directory, null);
      final renamed = await sessionRepository.renameSession(
        session.sessionId,
        title,
      );
      _sessions = _sessions
          .map((item) => item.sessionId == renamed.sessionId ? renamed : item)
          .toList(growable: false);
      return renamed;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  bool canDeleteSession(
    SessionSummary session,
    SessionExperienceGateway? gateway,
  ) =>
      !session.status.isActive &&
      session.status != SessionStatus.recovering &&
      !(hasActiveCapture && _capture.sessionId == session.sessionId) &&
      !_recoveryCandidates.any((r) => r.sessionId == session.sessionId) &&
      !(gateway?.isTranscriptionFinishing(session.sessionId) ?? false);

  Future<void> deleteSession(SessionSummary session) async {
    if (!canDeleteSession(session, null)) {
      throw StateError(l10n.thisRecordingCannotBeDeletedInIts);
    }
    final result = await deleteSessions([session.sessionId], null);
    if (result.remainingIds.isNotEmpty) {
      throw result.deletionError ??
          StateError(l10n.thisRecordingCannotBeDeletedInIts);
    }
  }

  Future<SessionDeletionResult> deleteSessions(
    Iterable<String> sessionIds,
    SessionExperienceGateway? gateway,
  ) async {
    final selected = sessionIds.toSet();
    final deleted = <String>{};
    if (_busy || selected.isEmpty) {
      return SessionDeletionResult(deletedIds: deleted, remainingIds: selected);
    }
    _busy = true;
    notifyListeners();
    Object? deletionError;
    try {
      // A record may have been removed or started processing while the user
      // was looking at the confirmation. Only act on the confirmed IDs.
      final current = await sessionRepository.listSessions();
      final byId = {for (final row in current) row.sessionId: row};
      for (final id in selected) {
        final record = byId[id];
        if (record != null) {
          if (!canDeleteSession(record, gateway)) {
            throw StateError(l10n.thisRecordingCannotBeDeletedInIts);
          }
          await sessionRepository.deleteSession(id);
        }
        deleted.add(id);
      }
    } catch (error) {
      deletionError = error;
    }
    try {
      // Keep acknowledged deletes even when the list or disk counters fail
      // to reload; those reads cannot undo a completed filesystem deletion.
      final refreshError = await _refreshInventory();
      if (_sessionsError != null && deleted.isNotEmpty) {
        _sessions = _sessions
            .where((r) => !deleted.contains(r.sessionId))
            .toList();
      } else if (_sessionsError == null && deletionError != null) {
        final present = _sessions.map((r) => r.sessionId).toSet();
        deleted.addAll(selected.difference(present));
      }
      _error = refreshError;
      return SessionDeletionResult(
        deletedIds: Set.unmodifiable(deleted),
        remainingIds: selected.difference(deleted),
        refreshError: refreshError,
        deletionError: deletionError,
      );
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> openSystemSettings() => systemGateway.openSystemSettings();

  Future<void>? _permissionRequest;
  bool get requestingPermission => _permissionRequest != null;

  Future<void> requestPermission(ProductPermission permission) {
    final pending = _permissionRequest;
    if (pending != null) return pending;
    late final Future<void> operation;
    operation = _requestAndRefreshPermission(permission).whenComplete(() {
      if (identical(_permissionRequest, operation)) _permissionRequest = null;
      notifyListeners();
    });
    _permissionRequest = operation;
    notifyListeners();
    return operation;
  }

  Future<void> _requestAndRefreshPermission(
    ProductPermission permission,
  ) async {
    await systemGateway.requestPermission(permission);
    await refreshSystemOverview();
  }

  // A read started before a permission prompt must not overwrite its result.
  Future<void> refreshSystemOverview() {
    final next = _systemReadTail.then((_) => _readSystemOverview());
    _systemReadTail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _readSystemOverview() async {
    try {
      _system = await systemGateway.overview();
      if (_systemError != null && identical(_error, _systemError)) {
        _error = null;
      }
      _systemError = null;
    } catch (error) {
      _systemError = error;
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> _requirePermission(ProductPermission permission) async {
    try {
      final pending = _permissionRequest;
      if (pending != null) await pending;
      // Re-read at the point of use: Settings may have revoked a cached grant.
      await refreshSystemOverview();
      if (_permissionStatus(permission).canRequest) {
        await requestPermission(permission);
      }
    } catch (_) {
      throw ProductPermissionException(
        permission,
        ProductPermissionStatus.unknown,
      );
    }
    final status = _permissionStatus(permission);
    if (status != ProductPermissionStatus.authorized) {
      throw ProductPermissionException(permission, status);
    }
  }

  ProductPermissionStatus _permissionStatus(ProductPermission permission) =>
      permission == ProductPermission.microphone
      ? _system.microphonePermission
      : _system.cameraPermission;

  Future<Map<Object?, Object?>> openCamera() {
    final session = _pendingActions;
    return _runCaptureAction(CaptureAction.camera, () async {
      await _requirePermission(ProductPermission.camera);
      if (!_acceptsAnnotations || !identical(session, _pendingActions)) {
        throw StateError('Camera no longer belongs to this recording');
      }
      return captureGateway.openCamera();
    });
  }

  Future<Map<Object?, Object?>> addBookmark() =>
      _runCaptureAction(CaptureAction.bookmark, captureGateway.addBookmark);

  Future<Map<Object?, Object?>> addThought(
    String text, {
    required ThoughtAnchor anchor,
  }) {
    if (anchor.sessionId.isEmpty ||
        anchor.sessionId != _capture.sessionId ||
        anchor.sample < 0 ||
        anchor.sample > _capture.committedSamples) {
      throw StateError('Note no longer belongs to this recording');
    }
    return _runCaptureAction(
      CaptureAction.thought,
      () => captureGateway.addThought(text, anchor: anchor),
    );
  }

  void markCameraPurposeExplained() {
    _cameraPurposeExplained = true;
  }

  void acknowledgeBackgroundExit() {
    _backgroundExitAcknowledgedSessionId = _capture.sessionId;
  }

  Future<void> refreshCaptureTimeline() {
    final directory = _capture.directory;
    final session = _capture.sessionId;
    bool current() =>
        !_disposed &&
        directory == _capture.directory &&
        session == _capture.sessionId;
    if (directory.isEmpty) {
      _captureTimeline = const [];
      _timelineError = null;
      notifyListeners();
      return Future<void>.value();
    }
    // The native event and method reply can both request a refresh. Share
    // only a queued read, never a read that began before the latest write.
    final queued = _queuedTimelineRefresh;
    if (queued != null) return queued;
    final refresh = _timelineRefreshTail.then((_) async {
      if (!current()) return;
      _queuedTimelineRefresh = null;
      try {
        final rows = await captureGateway.timeline(directory);
        if (!current()) return;
        // During capture rows are appended or updated in place. Never replace
        // a complete snapshot with a truncated read from a busy store.
        if (_capture.isActiveCapture && rows.length < _captureTimeline.length) {
          _timelineError = StateError('Incomplete capture timeline');
          notifyListeners();
          return;
        }
        _captureTimeline = rows;
        _timelineError = null;
      } catch (error) {
        if (!current()) return;
        _timelineError = error;
      }
      notifyListeners();
    });
    _queuedTimelineRefresh = refresh;
    _timelineRefreshTail = refresh.catchError((_) {});
    return refresh;
  }

  void clearError() {
    if (_error == null) return;
    _error = null;
    notifyListeners();
  }

  void _handleCaptureEvent(CaptureSnapshot snapshot) {
    final previousState = _capture.state;
    final previousSession = _capture.sessionId;
    _capture = snapshot;
    notifyListeners();
    if (const {
      'image',
      'image_failed',
      'bookmark',
      'thought',
      'user_pause_began',
      'user_pause_ended',
    }.contains(snapshot.event)) {
      unawaited(refreshCaptureTimeline());
    }
    if (previousState != snapshot.state ||
        previousSession != snapshot.sessionId ||
        snapshot.event == 'session_stopped') {
      unawaited(refreshSessions());
      if (snapshot.event == 'session_stopped') {
        unawaited(_refreshRecoveryCandidates().then((_) => notifyListeners()));
      }
    }
  }

  void _handleBackgroundError(Object error, StackTrace stackTrace) {
    _error = error;
    notifyListeners();
  }

  Future<void> _refreshRecoveryCandidates() async {
    try {
      _recoveryCandidates = await captureGateway.scanRecovery();
    } catch (error) {
      _error ??= error;
    }
  }

  Future<Map<Object?, Object?>> _runCaptureAction(
    CaptureAction action,
    Future<Map<Object?, Object?>> Function() operation,
  ) async {
    if (!canStartCaptureAction(action)) {
      throw StateError(l10n.notesCannotBeAddedInTheCurrent);
    }
    final pending = _pendingActions;
    pending.add(action);
    notifyListeners();
    final Map<Object?, Object?> result;
    try {
      result = await operation();
    } finally {
      // Release as soon as native storage replies. A slow timeline query
      // must not disable the dock or leave an already saved note open.
      pending.remove(action);
      if (!_disposed && identical(pending, _pendingActions)) notifyListeners();
    }
    if (!_disposed && identical(pending, _pendingActions)) {
      final refresh = refreshCaptureTimeline();
      if (action == CaptureAction.bookmark) {
        // The confirmation can include its ordinal after the read succeeds.
        await refresh;
      } else {
        unawaited(refresh);
      }
    }
    return result;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(refresh());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    bailian?.removeListener(notifyListeners);
    modelOperationChanges?.removeListener(notifyListeners);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_captureSubscription?.cancel());
    unawaited(_sessionSubscription?.cancel());
    super.dispose();
  }
}
