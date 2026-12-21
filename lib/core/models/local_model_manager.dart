import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:path_provider/path_provider.dart';

import 'local_model_download.dart';
import 'local_model_failure.dart';
import 'local_model_installer.dart';
import 'local_model_manifest.dart';
import 'local_model_runtime.dart';
import 'local_model_storage.dart';

export 'local_model_download.dart';
export 'local_model_failure.dart';
export 'local_model_storage.dart' hide writeModelJsonAtomically;

enum LocalModelInstallPhase {
  unavailable,
  bundled,
  paused,
  downloading,
  verifying,
  installing,
  switching,
  removing,
  installed,
  active,
  failed,
}

const _refinementSuggestionFileName = 'refinement_suggestion_v2.json';
const _refinementSuggestionSchemaVersion = 2;

class LocalModelInstallState {
  const LocalModelInstallState({
    required this.manifest,
    required this.phase,
    this.downloadedBytes = 0,
    this.resumedFromBytes = 0,
    this.bytesPerSecond = 0,
    this.message,
  });

  final LocalModelManifest manifest;
  final LocalModelInstallPhase phase;
  final int downloadedBytes;
  final int resumedFromBytes;
  final double bytesPerSecond;
  final String? message;

  int get totalBytes => manifest.downloadable
      ? manifest.downloadByteCount
      : manifest.installedByteCount;

  double? get progress {
    if (totalBytes <= 0) return null;
    return (downloadedBytes / totalBytes).clamp(0, 1);
  }

  bool get installed =>
      phase == LocalModelInstallPhase.bundled ||
      phase == LocalModelInstallPhase.installed ||
      phase == LocalModelInstallPhase.active;

  bool get busy =>
      phase == LocalModelInstallPhase.downloading ||
      phase == LocalModelInstallPhase.verifying ||
      phase == LocalModelInstallPhase.installing ||
      phase == LocalModelInstallPhase.switching ||
      phase == LocalModelInstallPhase.removing;

  LocalModelInstallState copyWith({
    LocalModelInstallPhase? phase,
    int? downloadedBytes,
    int? resumedFromBytes,
    double? bytesPerSecond,
    String? message,
    bool clearMessage = false,
    bool clearTransferMetrics = false,
  }) => LocalModelInstallState(
    manifest: manifest,
    phase: phase ?? this.phase,
    downloadedBytes: downloadedBytes ?? this.downloadedBytes,
    resumedFromBytes: clearTransferMetrics
        ? 0
        : (resumedFromBytes ?? this.resumedFromBytes),
    bytesPerSecond: clearTransferMetrics
        ? 0
        : (bytesPerSecond ?? this.bytesPerSecond),
    message: clearMessage ? null : (message ?? this.message),
  );
}

class LocalModelManagerSnapshot {
  const LocalModelManagerSnapshot({
    required this.initialized,
    required this.activeRealtimeModelId,
    required this.models,
    this.refinementSuggestionDismissed = false,
    this.globalMessage,
  });

  const LocalModelManagerSnapshot.loading()
    : initialized = false,
      activeRealtimeModelId = lightweightRealtimeModelId,
      models = const [],
      refinementSuggestionDismissed = false,
      globalMessage = null;

  final bool initialized;
  final String activeRealtimeModelId;
  final List<LocalModelInstallState> models;
  final bool refinementSuggestionDismissed;
  final String? globalMessage;

  LocalModelInstallState? stateFor(String modelId) {
    for (final state in models) {
      if (state.manifest.id == modelId) return state;
    }
    return null;
  }

  bool get hasOperation => models.any((state) => state.busy);

  bool get shouldSuggestRefinementDownload {
    if (!initialized || refinementSuggestionDismissed) return false;
    return stateFor(senseVoiceRefinementModelId)?.installed != true;
  }
}

typedef LocalModelRootResolver = Future<Directory> Function();
typedef LocalModelResourceBusy = bool Function();

class LocalModelManager extends ChangeNotifier
    implements LocalModelRuntimeResolver {
  LocalModelManager({
    List<LocalModelManifest>? catalog,
    LocalModelRootResolver? rootResolver,
    LocalModelArtifactDownloader? downloader,
    LocalModelArchiveExtractor? extractor,
    LocalModelAssetSource? assetSource,
    LocalModelStorageProbe? storageProbe,
    LocalModelResourceBusy? resourceBusy,
  }) : catalog = List.unmodifiable(catalog ?? OfficialLocalModelCatalog.models),
       _rootResolver = rootResolver ?? _defaultRootResolver,
       _downloader = downloader ?? HttpLocalModelArtifactDownloader(),
       _extractor = extractor ?? const TarBzip2LocalModelArchiveExtractor(),
       _assetSource = assetSource ?? const BundleLocalModelAssetSource(),
       _storageProbe = storageProbe ?? const PlatformLocalModelStorageProbe(),
       _resourceBusy = resourceBusy ?? _neverBusy;

  final List<LocalModelManifest> catalog;
  final LocalModelRootResolver _rootResolver;
  final LocalModelArtifactDownloader _downloader;
  final LocalModelArchiveExtractor _extractor;
  final LocalModelAssetSource _assetSource;
  final LocalModelStorageProbe _storageProbe;
  final LocalModelResourceBusy _resourceBusy;
  final Map<String, LocalModelInstallState> _states = {};
  final Map<String, LocalModelCancellation> _cancellations = {};

  late LocalModelInstaller _installer;
  Future<LocalModelInstallState?>? _realtimePreflight;
  Future<void>? _initialization;
  Future<void>? _refinementSuggestionPersistence;
  bool _initialized = false;
  bool _refinementSuggestionDismissed = false;
  RealtimeModelRuntimeSwitcher? _runtimeSwitcher;
  String _activeRealtimeModelId = lightweightRealtimeModelId;
  String? _globalMessage;

  LocalModelManagerSnapshot get snapshot => LocalModelManagerSnapshot(
    initialized: _initialized,
    activeRealtimeModelId: _activeRealtimeModelId,
    models: [
      for (final manifest in catalog)
        _states[manifest.id] ??
            LocalModelInstallState(
              manifest: manifest,
              phase: LocalModelInstallPhase.unavailable,
            ),
    ],
    refinementSuggestionDismissed: _refinementSuggestionDismissed,
    globalMessage: _globalMessage,
  );

  bool get hasOperation =>
      _realtimePreflight != null || _states.values.any((state) => state.busy);

  void attachRuntimeSwitcher(RealtimeModelRuntimeSwitcher switcher) {
    _runtimeSwitcher = switcher;
  }

  Future<void> initialize() {
    final existing = _initialization;
    if (existing != null) return existing;
    late final Future<void> future;
    future = () async {
      try {
        await _initializeOnce();
      } finally {
        if (!_initialized && identical(_initialization, future)) {
          _initialization = null;
        }
      }
    }();
    _initialization = future;
    return future;
  }

  Future<void> _initializeOnce() async {
    final root = await _rootResolver();
    _installer = LocalModelInstaller(root, _extractor, _assetSource);
    await root.create(recursive: true);
    _refinementSuggestionDismissed = await _readRefinementSuggestion(root);
    try {
      await _storageProbe.prepareStorage(root.path);
    } catch (_) {
      _globalMessage = l10n.couldNotExcludeTheModelFolderFrom;
    }
    await _installer.cleanStaging();
    for (final manifest in catalog) {
      if (manifest.bundled) {
        try {
          await _installer.ensureBundledModel(manifest);
          _states[manifest.id] = LocalModelInstallState(
            manifest: manifest,
            phase: LocalModelInstallPhase.bundled,
            downloadedBytes: manifest.installedByteCount,
          );
        } catch (error) {
          _states[manifest.id] = LocalModelInstallState(
            manifest: manifest,
            phase: LocalModelInstallPhase.failed,
            message: localModelFailureMessage(error),
          );
        }
      } else {
        final installed = await _installer.hasValidInstallMarker(manifest);
        var partialBytes = await _installer.downloadedBytes(manifest);
        if (installed && partialBytes > 0) {
          await _installer.deleteDownloads(manifest);
          partialBytes = 0;
        }
        _states[manifest.id] = LocalModelInstallState(
          manifest: manifest,
          phase: installed
              ? LocalModelInstallPhase.installed
              : partialBytes > 0
              ? LocalModelInstallPhase.paused
              : LocalModelInstallPhase.unavailable,
          downloadedBytes: installed
              ? manifest.downloadByteCount
              : partialBytes,
          message: !installed && partialBytes > 0
              ? l10n.yourDownloadProgressIsSavedYouCan
              : null,
        );
      }
    }
    final restoredSelection = await _restoreActiveSelection(root);
    if (!restoredSelection) {
      await _persistActiveSelection(
        root,
        _manifest(lightweightRealtimeModelId),
      );
    }
    final selected = _manifest(_activeRealtimeModelId);
    if (_states[selected.id]?.installed == true) {
      await _checkSelectedRealtimeModel(selected);
    }
    _refreshActivePhases();
    _initialized = true;
    notifyListeners();
  }

  Future<void> download(String modelId) async {
    await initialize();
    final manifest = _manifest(modelId);
    if (!manifest.downloadable) {
      throw LocalModelOperationException(l10n.thisModelIsIncludedWithTheApp);
    }
    _ensureResourcesIdle();
    if (hasOperation) {
      throw LocalModelOperationException(
        l10n.anotherModelOperationIsInProgress,
      );
    }
    final previous = _states[modelId]!;
    // Reserve the install before filesystem checks so two repairs cannot share a temporary file.
    _setState(modelId, LocalModelInstallPhase.verifying, clearMessage: true);
    final int existing;
    try {
      if (previous.installed) {
        try {
          await _installer.verifyInstalledFiles(
            manifest,
            fullHash: true,
            reuseRealtimeHash: true,
          );
          _setState(
            modelId,
            LocalModelInstallPhase.installed,
            downloadedBytes: manifest.downloadByteCount,
          );
          return;
        } on LocalModelOperationException {
          // The old copy failed verification. Install a freshly checked replacement below.
        }
      }
      existing = await _installer.downloadedBytes(manifest);
      await _ensureStorage(manifest, existing);
      _ensureResourcesIdle();
    } catch (error) {
      _setState(
        modelId,
        LocalModelInstallPhase.failed,
        message: localModelFailureMessage(error),
      );
      rethrow;
    }
    final cancellation = LocalModelCancellation();
    _cancellations[modelId] = cancellation;
    final transferClock = Stopwatch()..start();
    var transferBaseBytes = existing;
    _setState(
      modelId,
      LocalModelInstallPhase.downloading,
      downloadedBytes: existing,
      resumedFromBytes: transferBaseBytes,
      bytesPerSecond: 0,
      clearMessage: true,
    );
    var lastReportedBytes = existing;

    void resetTransferMetrics(int downloaded, {String? message}) {
      transferBaseBytes = downloaded;
      lastReportedBytes = downloaded;
      transferClock
        ..reset()
        ..start();
      _setState(
        modelId,
        LocalModelInstallPhase.downloading,
        downloadedBytes: downloaded,
        resumedFromBytes: downloaded,
        bytesPerSecond: 0,
        message: message,
        clearMessage: message == null,
      );
    }

    void reportProgress(int downloaded) {
      if (cancellation.isCancelled) return;
      if (downloaded < lastReportedBytes) {
        resetTransferMetrics(downloaded);
        return;
      }
      if (downloaded != manifest.downloadByteCount &&
          downloaded - lastReportedBytes < 512 * 1024) {
        return;
      }
      lastReportedBytes = downloaded;
      final elapsedSeconds =
          transferClock.elapsedMicroseconds / Duration.microsecondsPerSecond;
      final speed = elapsedSeconds > 0
          ? (downloaded - transferBaseBytes) / elapsedSeconds
          : 0.0;
      _setState(
        modelId,
        LocalModelInstallPhase.downloading,
        downloadedBytes: downloaded,
        resumedFromBytes: transferBaseBytes,
        bytesPerSecond: speed,
        clearMessage: true,
      );
    }

    try {
      var completedBytes = 0;
      for (final artifact in manifest.artifacts) {
        final part = _installer.downloadFile(manifest, artifact);
        await part.parent.create(recursive: true);
        final partBytes = await part.exists() ? await part.length() : 0;
        if (partBytes > artifact.byteCount) {
          await part.delete();
        }
        var verified = false;
        for (
          var sourceIndex = 0;
          sourceIndex < artifact.downloadSources.length;
          sourceIndex++
        ) {
          final source = artifact.downloadSources[sourceIndex];
          try {
            await _downloader.download(
              uri: source.uri,
              destination: part,
              expectedBytes: artifact.byteCount,
              cancellation: cancellation,
              onProgress: (bytes) => reportProgress(completedBytes + bytes),
            );
            _ensureResourcesIdle();
            _setState(
              modelId,
              LocalModelInstallPhase.verifying,
              downloadedBytes: completedBytes + artifact.byteCount,
              clearMessage: true,
              clearTransferMetrics: true,
            );
            await _installer.verifyArtifact(part, artifact);
            verified = true;
            break;
          } on LocalModelDownloadPaused {
            rethrow;
          } catch (error) {
            final integrityFailure = error is LocalModelIntegrityException;
            final sourceFailure = error is LocalModelDownloadSourceException;
            final hasFallback =
                sourceIndex + 1 < artifact.downloadSources.length;
            if ((!sourceFailure && !integrityFailure) || !hasFallback) {
              if (integrityFailure && await part.exists()) {
                await part.delete();
              }
              if (sourceFailure) {
                throw LocalModelDownloadSourceException(
                  l10n.downloadFromFailed(
                    source.name,
                    localModelFailureMessage(error),
                  ),
                );
              }
              rethrow;
            }
            if (integrityFailure && await part.exists()) {
              await part.delete();
            }
            final retainedBytes = await part.exists() ? await part.length() : 0;
            final fallback = artifact.downloadSources[sourceIndex + 1];
            resetTransferMetrics(
              completedBytes + retainedBytes,
              message: integrityFailure
                  ? l10n.verificationFailedForDownloadingAgainFrom(
                      source.name,
                      fallback.name,
                    )
                  : l10n.isUnavailableSwitchingTo(source.name, fallback.name),
            );
          }
        }
        if (!verified) {
          throw LocalModelOperationException(
            l10n.noModelDownloadSourceIsAvailable,
          );
        }
        completedBytes += artifact.byteCount;
      }
      _ensureResourcesIdle();
      _setState(
        modelId,
        LocalModelInstallPhase.installing,
        downloadedBytes: manifest.downloadByteCount,
        clearMessage: true,
        clearTransferMetrics: true,
      );
      await _installer.installDownload(
        manifest,
        onProgress: (elapsed, bytes, verifying) {
          final time =
              '${elapsed.inMinutes}:${(elapsed.inSeconds % 60).toString().padLeft(2, '0')}';
          _setState(
            manifest.id,
            LocalModelInstallPhase.installing,
            message: verifying
                ? l10n.modelInstallVerifying(time)
                : l10n.modelInstallExtracting(_formatBytes(bytes), time),
          );
        },
      );
      _setState(
        modelId,
        LocalModelInstallPhase.installed,
        downloadedBytes: manifest.downloadByteCount,
        clearMessage: true,
        clearTransferMetrics: true,
      );
      await _installer.deleteDownloads(manifest);
    } on LocalModelDownloadPaused {
      final bytes = await _installer.downloadedBytes(manifest);
      _setState(
        modelId,
        LocalModelInstallPhase.paused,
        downloadedBytes: bytes,
        message: l10n.downloadPausedSavedYouCanResumeFrom(_formatBytes(bytes)),
      );
    } catch (error) {
      final bytes = await _installer.downloadedBytes(manifest);
      _setState(
        modelId,
        LocalModelInstallPhase.failed,
        downloadedBytes: bytes,
        message: localModelFailureMessage(error),
      );
      rethrow;
    } finally {
      _cancellations.remove(modelId);
    }
  }

  void pause(String modelId) => _cancellations[modelId]?.cancel();

  Future<void> restartDownload(String modelId) async {
    await initialize();
    _ensureResourcesIdle();
    if (hasOperation) {
      throw LocalModelOperationException(
        l10n.anotherModelOperationIsInProgress,
      );
    }
    final manifest = _manifest(modelId);
    if (!manifest.downloadable) {
      throw LocalModelOperationException(l10n.thisModelIsIncludedWithTheApp);
    }
    await _installer.deleteDownloads(manifest);
    _setState(
      modelId,
      LocalModelInstallPhase.unavailable,
      downloadedBytes: 0,
      clearMessage: true,
      clearTransferMetrics: true,
    );
    await download(modelId);
  }

  Future<void> dismissRefinementSuggestion() async {
    if (!_initialized) await initialize();
    if (_refinementSuggestionDismissed) {
      await _refinementSuggestionPersistence;
      return;
    }
    _refinementSuggestionDismissed = true;
    notifyListeners();
    late final Future<void> persistence;
    persistence = writeModelJsonAtomically(
      File('${_installer.root.path}/$_refinementSuggestionFileName'),
      {'schemaVersion': _refinementSuggestionSchemaVersion, 'dismissed': true},
    );
    _refinementSuggestionPersistence = persistence;
    try {
      await persistence;
    } catch (_) {
      _refinementSuggestionDismissed = false;
      notifyListeners();
      rethrow;
    } finally {
      if (identical(_refinementSuggestionPersistence, persistence)) {
        _refinementSuggestionPersistence = null;
      }
    }
  }

  Future<void> verify(String modelId) async {
    await initialize();
    if (hasOperation) {
      throw LocalModelOperationException(
        l10n.anotherModelOperationIsInProgress,
      );
    }
    _ensureResourcesIdle();
    final manifest = _manifest(modelId);
    final previous = _states[modelId];
    if (previous?.installed != true) {
      throw LocalModelOperationException(l10n.theModelIsNotInstalled);
    }
    _setState(modelId, LocalModelInstallPhase.verifying, clearMessage: true);
    try {
      await _installer.verifyInstalledFiles(manifest, fullHash: true);
      _setState(
        modelId,
        modelId == _activeRealtimeModelId
            ? LocalModelInstallPhase.active
            : manifest.bundled
            ? LocalModelInstallPhase.bundled
            : LocalModelInstallPhase.installed,
        message: l10n.verificationPassed,
      );
    } catch (error) {
      _setState(
        modelId,
        LocalModelInstallPhase.failed,
        message: localModelFailureMessage(error),
      );
      rethrow;
    }
  }

  Future<void> activateRealtime(String modelId) async {
    await initialize();
    _ensureResourcesIdle();
    if (hasOperation) {
      throw LocalModelOperationException(
        l10n.anotherModelOperationIsInProgress,
      );
    }
    final manifest = _manifest(modelId);
    if (manifest.kind != LocalModelKind.realtime) {
      throw LocalModelOperationException(l10n.aRefinementModelCannotBeUsedFor);
    }
    if (modelId == _activeRealtimeModelId) {
      final missing = await missingSelectedRealtimeModel();
      if (missing != null) {
        throw LocalModelOperationException(
          l10n.isNotFullyInstalled(manifest.name),
        );
      }
      return;
    }
    final switcher = _runtimeSwitcher;
    if (switcher == null) {
      throw LocalModelOperationException(
        l10n.theLiveTranscriptionEngineIsNotReady,
      );
    }
    final previous = _activeRealtimeModelId;
    RealtimeModelFiles? previousFiles;
    var runtimeSwitched = false;
    var candidateVerified = false;
    _globalMessage = null;
    // Reserve the operation before the first file read: hashing can take seconds
    // on older phones, and concurrent taps must not race native model lifetimes.
    _setState(modelId, LocalModelInstallPhase.verifying, clearMessage: true);
    try {
      final candidate = await _realtimeFiles(manifest);
      candidateVerified = true;
      try {
        previousFiles = await _realtimeFiles(_manifest(previous));
      } catch (error) {
        final state = _states[previous]!;
        if (state.installed) {
          _setState(
            previous,
            LocalModelInstallPhase.failed,
            message: localModelFailureMessage(error),
          );
        }
      }
      _ensureResourcesIdle();
      _setState(modelId, LocalModelInstallPhase.switching, clearMessage: true);
      await switcher.switchToRealtimeModel(candidate);
      runtimeSwitched = true;
      await _persistActiveSelection(_installer.root, manifest);
      _activeRealtimeModelId = modelId;
      _states[modelId] = _states[modelId]!.copyWith(
        phase: LocalModelInstallPhase.installed,
      );
      _globalMessage = l10n.switchedTo(manifest.name);
      _refreshActivePhases();
      notifyListeners();
    } catch (error) {
      Object? rollbackError;
      if (runtimeSwitched) {
        try {
          if (previousFiles == null) {
            await switcher.resetRealtimeModel();
          } else {
            await switcher.switchToRealtimeModel(previousFiles);
          }
        } catch (value) {
          rollbackError = value;
        }
      }
      _activeRealtimeModelId = previous;
      _refreshActivePhases();
      _globalMessage = rollbackError != null
          ? l10n.theSwitchCouldNotBeSavedAnd
          : previousFiles == null
          ? localModelFailureMessage(error)
          : l10n.switchFailedStillUsing(_manifest(previous).name);
      _setState(
        modelId,
        candidateVerified
            ? LocalModelInstallPhase.installed
            : LocalModelInstallPhase.failed,
        message: rollbackError == null
            ? localModelFailureMessage(error)
            : l10n.restoreFailed(
                localModelFailureMessage(error),
                localModelFailureMessage(rollbackError),
              ),
      );
      if (rollbackError != null) {
        throw LocalModelOperationException(_globalMessage!);
      }
      rethrow;
    }
  }

  Future<void> remove(String modelId) async {
    await initialize();
    _ensureResourcesIdle();
    if (hasOperation) {
      throw LocalModelOperationException(
        l10n.anotherModelOperationIsInProgress,
      );
    }
    final manifest = _manifest(modelId);
    if (manifest.bundled) {
      throw LocalModelOperationException(
        l10n.theBuiltInLightweightModelCannotBe,
      );
    }
    if (modelId == _activeRealtimeModelId) {
      throw LocalModelOperationException(
        l10n.theActiveLiveModelCannotBeDeleted,
      );
    }
    _setState(modelId, LocalModelInstallPhase.removing, clearMessage: true);
    try {
      await _installer.remove(manifest);
      _setState(
        modelId,
        LocalModelInstallPhase.unavailable,
        downloadedBytes: 0,
        clearMessage: true,
      );
    } catch (error) {
      _setState(
        modelId,
        LocalModelInstallPhase.installed,
        message: l10n.couldNotDeleteTheModelItIs(
          localModelFailureMessage(error),
        ),
      );
      rethrow;
    }
  }

  /// Keeps the user's selected model even if its on-disk copy was removed.
  Future<LocalModelInstallState?> missingSelectedRealtimeModel() async {
    await initialize();
    final pending = _realtimePreflight;
    if (pending != null) return pending;
    if (hasOperation) {
      throw LocalModelOperationException(
        l10n.anotherModelOperationIsInProgress,
      );
    }
    return _realtimePreflight ??= _checkSelectedRealtimeModel(
      _manifest(_activeRealtimeModelId),
    ).whenComplete(() => _realtimePreflight = null);
  }

  Future<LocalModelInstallState?> _checkSelectedRealtimeModel(
    LocalModelManifest manifest,
  ) async {
    try {
      await _realtimeFiles(manifest);
    } catch (error) {
      final state = _states[manifest.id]!;
      if (state.installed || manifest.bundled) {
        _setState(
          manifest.id,
          LocalModelInstallPhase.failed,
          message: localModelFailureMessage(error),
        );
      }
      return _states[manifest.id];
    }
    final state = _states[manifest.id]!;
    if (!state.installed && !state.busy) {
      _setState(
        manifest.id,
        LocalModelInstallPhase.installed,
        downloadedBytes: manifest.downloadable
            ? manifest.downloadByteCount
            : manifest.installedByteCount,
        clearMessage: true,
      );
    }
    return null;
  }

  @override
  Future<RealtimeModelFiles> activeRealtimeModelFiles() async {
    final missing = await missingSelectedRealtimeModel();
    if (missing != null) {
      throw LocalModelOperationException(
        missing.message ?? l10n.isNotFullyInstalled(missing.manifest.name),
      );
    }
    return _realtimeFiles(_manifest(_activeRealtimeModelId));
  }

  @override
  Future<RefinementModelFiles?> refinementModelFiles() async {
    await initialize();
    final manifest = _manifest(senseVoiceRefinementModelId);
    if (_states[manifest.id]?.installed != true) return null;
    try {
      final paths = await _installer.installedPaths(manifest, fullHash: false);
      return RefinementModelFiles(
        modelId: manifest.id,
        modelPath: paths['model']!,
        tokensPath: paths['tokens']!,
      );
    } catch (error) {
      _setState(
        manifest.id,
        LocalModelInstallPhase.failed,
        message: localModelFailureMessage(error),
      );
      return null;
    }
  }

  @override
  Future<SpeakerDiarizationModelFiles?> speakerDiarizationModelFiles() async {
    await initialize();
    final manifest = _manifest(speakerDiarizationModelId);
    if (_states[manifest.id]?.installed != true) return null;
    try {
      final paths = await _installer.installedPaths(manifest, fullHash: false);
      return SpeakerDiarizationModelFiles(
        modelId: manifest.id,
        segmentationPath: paths['segmentation']!,
        embeddingPath: paths['embedding']!,
      );
    } catch (error) {
      _setState(
        manifest.id,
        LocalModelInstallPhase.failed,
        message: localModelFailureMessage(error),
      );
      return null;
    }
  }

  Future<RealtimeModelFiles> _realtimeFiles(LocalModelManifest manifest) async {
    late final Map<String, String> paths;
    try {
      paths = await _installer.installedPaths(
        manifest,
        fullHash: true,
        reuseRealtimeHash: true,
      );
    } catch (_) {
      if (!manifest.bundled) rethrow;
      await _installer.ensureBundledModel(manifest, force: true);
      // Staged files were hashed before the atomic replacement.
      paths = await _installer.installedPaths(manifest, fullHash: false);
    }
    return RealtimeModelFiles(modelId: manifest.id, paths: paths);
  }

  Future<void> _ensureStorage(
    LocalModelManifest manifest,
    int downloadedBytes,
  ) async {
    int? available;
    try {
      available = await _storageProbe.availableBytes(_installer.root.path);
    } catch (_) {
      throw LocalModelOperationException(
        l10n.couldNotCheckAvailableStorageDownloadStopped,
      );
    }
    if (available == null) return;
    final remainingDownload = manifest.downloadByteCount - downloadedBytes;
    final extractionReserve = manifest.installedByteCount * 2;
    const safetyReserve = 64 * 1024 * 1024;
    final required = remainingDownload + extractionReserve + safetyReserve;
    if (available < required) {
      throw LocalModelOperationException(
        l10n.notEnoughStorageAtLeastOfFree(_formatBytes(required)),
      );
    }
  }

  void _ensureResourcesIdle() {
    if (_resourceBusy()) {
      throw LocalModelOperationException(
        l10n.recordingTranscriptionRecoveryOrRefinementIsIn,
      );
    }
  }

  Future<bool> _restoreActiveSelection(Directory root) async {
    final pointer = File('${root.path}/active_realtime_v1.json');
    if (!await pointer.exists()) return false;
    try {
      final decoded = jsonDecode(await pointer.readAsString());
      if (decoded is! Map || decoded['schemaVersion'] != 1) return false;
      final modelId = decoded['modelId'] as String?;
      if (modelId == null) return false;
      final manifest = _manifest(modelId);
      if (manifest.kind != LocalModelKind.realtime) {
        return false;
      }
      _activeRealtimeModelId = modelId;
      return true;
    } catch (_) {
      _activeRealtimeModelId = lightweightRealtimeModelId;
      return false;
    }
  }

  Future<void> _persistActiveSelection(
    Directory root,
    LocalModelManifest manifest,
  ) => writeModelJsonAtomically(File('${root.path}/active_realtime_v1.json'), {
    'schemaVersion': 1,
    'modelId': manifest.id,
    'version': manifest.version,
    'installationName': manifest.installationName,
  });

  Future<bool> _readRefinementSuggestion(Directory root) async {
    final file = File('${root.path}/$_refinementSuggestionFileName');
    if (!await file.exists()) return false;
    try {
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map &&
          decoded['schemaVersion'] == _refinementSuggestionSchemaVersion &&
          decoded['dismissed'] == true;
    } catch (_) {
      return false;
    }
  }

  void _refreshActivePhases() {
    for (final entry in _states.entries.toList()) {
      final state = entry.value;
      if (state.busy || state.phase == LocalModelInstallPhase.failed) continue;
      if (entry.key == _activeRealtimeModelId && state.installed) {
        _states[entry.key] = state.copyWith(
          phase: LocalModelInstallPhase.active,
        );
      } else if (state.installed) {
        _states[entry.key] = state.copyWith(
          phase: state.manifest.bundled
              ? LocalModelInstallPhase.bundled
              : LocalModelInstallPhase.installed,
        );
      }
    }
  }

  void _setState(
    String modelId,
    LocalModelInstallPhase phase, {
    int? downloadedBytes,
    int? resumedFromBytes,
    double? bytesPerSecond,
    String? message,
    bool clearMessage = false,
    bool clearTransferMetrics = false,
  }) {
    final current =
        _states[modelId] ??
        LocalModelInstallState(
          manifest: _manifest(modelId),
          phase: LocalModelInstallPhase.unavailable,
        );
    _states[modelId] = current.copyWith(
      phase:
          phase == LocalModelInstallPhase.installed &&
              modelId == _activeRealtimeModelId
          ? LocalModelInstallPhase.active
          : phase,
      downloadedBytes: downloadedBytes,
      resumedFromBytes: resumedFromBytes,
      bytesPerSecond: bytesPerSecond,
      message: message,
      clearMessage: clearMessage,
      clearTransferMetrics: clearTransferMetrics,
    );
    notifyListeners();
  }

  LocalModelManifest _manifest(String modelId) {
    for (final manifest in catalog) {
      if (manifest.id == modelId) return manifest;
    }
    throw LocalModelOperationException(l10n.unknownModel(modelId));
  }

  static Future<Directory> _defaultRootResolver() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/MomentAI/Models');
  }

  static bool _neverBusy() => false;
}

String _formatBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
  return '${(bytes / (1024 * 1024)).ceil()} MB';
}
