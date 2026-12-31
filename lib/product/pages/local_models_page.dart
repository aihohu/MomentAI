import 'dart:async';

import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/models/local_model_manager.dart';
import '../../core/models/local_model_manifest.dart';
import '../app_coordinator.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/settings_navigation_row.dart';

class LocalTranscriptionModelsPage extends StatefulWidget {
  const LocalTranscriptionModelsPage({
    super.key,
    required this.coordinator,
    this.manager,
  });

  final AppCoordinator coordinator;
  final LocalModelManager? manager;

  @override
  State<LocalTranscriptionModelsPage> createState() =>
      _LocalTranscriptionModelsPageState();
}

class _LocalTranscriptionModelsPageState
    extends State<LocalTranscriptionModelsPage> {
  Object? _initializationError;
  late Listenable _listenable;

  @override
  void initState() {
    super.initState();
    _listenable = _mergedListenable();
    unawaited(_initialize());
  }

  @override
  void didUpdateWidget(covariant LocalTranscriptionModelsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.coordinator, widget.coordinator) ||
        !identical(oldWidget.manager, widget.manager)) {
      _listenable = _mergedListenable();
      unawaited(_initialize());
    }
  }

  Listenable _mergedListenable() => Listenable.merge([
    widget.coordinator,
    ?widget.manager,
    ?widget.coordinator.bailian?.settings,
  ]);

  Future<void> _initialize() async {
    try {
      await widget.manager?.initialize();
    } catch (error) {
      if (mounted) setState(() => _initializationError = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final manager = widget.manager;
    return AnimatedBuilder(
      animation: _listenable,
      builder: (context, _) {
        final snapshot = manager?.snapshot;
        return Scaffold(
          appBar: settingsAppBar(context, l10n.deviceSpeechModels),
          body: SettingsBody(
            child: snapshot == null
                ? _UnavailableCenter(
                    recording: widget.coordinator.hasActiveCapture,
                  )
                : !snapshot.initialized
                ? _LoadingCenter(
                    error: _initializationError,
                    onRetry: _initialize,
                  )
                : _buildContent(context, manager!, snapshot),
          ),
        );
      },
    );
  }

  Widget _buildContent(
    BuildContext context,
    LocalModelManager manager,
    LocalModelManagerSnapshot snapshot,
  ) {
    // The local manager keeps a selection even when Bailian is the default.
    final speech = widget.coordinator.bailian?.settings;
    final useLocalByDefault =
        speech?.enabled != true && speech?.loadFailed != true;
    final active = snapshot.stateFor(snapshot.activeRealtimeModelId);
    final refinement = snapshot.stateFor(senseVoiceRefinementModelId);
    final speaker = snapshot.stateFor(speakerDiarizationModelId);
    final realtime = snapshot.models
        .where((state) => state.manifest.kind == LocalModelKind.realtime)
        .toList(growable: false);
    final captureProtected =
        widget.coordinator.hasActiveCapture || widget.coordinator.isBusy;
    final protected =
        captureProtected ||
        snapshot.hasOperation ||
        widget.coordinator.isModelOperationActive;
    final blockedReason = captureProtected
        ? l10n.waitUntilRecordingRecoveryOrTranscriptionFinishes
        : snapshot.hasOperation
        ? l10n.anotherModelOperationIsInProgressPause
        : widget.coordinator.isModelOperationActive
        ? l10n.waitUntilSpeakerAnalysisFinishesBeforeManaging
        : null;
    return ListView(
      key: const Key('local-models-page'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        if (active != null && !active.installed)
          _MissingSelection(state: active),
        if (widget.coordinator.hasActiveCapture) ...[
          const SizedBox(height: 12),
          const _RecordingGuard(),
        ],
        if (snapshot.globalMessage != null) ...[
          const SizedBox(height: 12),
          _StatusNotice(message: snapshot.globalMessage!),
        ],
        if (blockedReason != null && !widget.coordinator.hasActiveCapture)
          Padding(
            padding: const EdgeInsets.only(top: ProductMetrics.inlineGap),
            child: _StatusNotice(message: blockedReason),
          ),
        if (blockedReason != null ||
            snapshot.globalMessage != null ||
            active != null && !active.installed)
          const SizedBox(height: ProductMetrics.groupGap),
        _SectionHeader(
          title: l10n.liveTranscription,
          subtitle: speech?.loadFailed == true
              ? l10n.speechStorageError
              : useLocalByDefault
              ? l10n.generateTextWhileRecordingSwitchBetweenInstalled
              : l10n.localModelsCloudHint,
        ),
        const SizedBox(height: 12),
        SettingsGroup(
          children: [
            for (var index = 0; index < realtime.length; index++)
              _ModelCard(
                state: realtime[index],
                useLocalByDefault: useLocalByDefault,
                protected: protected,
                onPrimary: () => _runPrimary(manager, realtime[index]),
                onPause: () => manager.pause(realtime[index].manifest.id),
                onVerify: () =>
                    _run(() => manager.verify(realtime[index].manifest.id)),
                onRestart: () => _confirmRestart(manager, realtime[index]),
                onRemove: () => _confirmRemove(manager, realtime[index]),
                removalBlockedReason: realtime[index].manifest.bundled
                    ? l10n.theBuiltInLightweightModelCannotBe549
                    : realtime[index].manifest.id ==
                          snapshot.activeRealtimeModelId
                    ? l10n.currentlyInUseSwitchModelsFirst
                    : protected
                    ? l10n.waitForTheCurrentModelOperationTo
                    : null,
              ),
          ],
        ),
        const SizedBox(height: ProductMetrics.groupGap),
        _SectionHeader(
          title: l10n.postAsrGroup,
          subtitle: l10n.afterRecordingAddPunctuationOrganizeParagraphsAnd,
        ),
        const SizedBox(height: 12),
        if (refinement != null)
          _ModelCard(
            state: refinement,
            protected: protected,
            onPrimary: () => _runPrimary(manager, refinement),
            onPause: () => manager.pause(refinement.manifest.id),
            onVerify: () => _run(() => manager.verify(refinement.manifest.id)),
            onRestart: () => _confirmRestart(manager, refinement),
            onRemove: () => _confirmRemove(manager, refinement),
            removalBlockedReason: refinement.manifest.bundled
                ? l10n.builtInModelsCannotBeDeleted
                : protected
                ? l10n.waitForTheCurrentModelOperationTo
                : null,
          ),
        const SizedBox(height: ProductMetrics.groupGap),
        _SectionHeader(
          title: l10n.speakerAnalysis,
          subtitle: l10n.distinguishSpeakersInARecordingWithoutIdentifying,
        ),
        const SizedBox(height: 12),
        if (speaker != null)
          _ModelCard(
            state: speaker,
            protected: protected,
            onPrimary: () => _runPrimary(manager, speaker),
            onPause: () => manager.pause(speaker.manifest.id),
            onVerify: () => _run(() => manager.verify(speaker.manifest.id)),
            onRestart: () => _confirmRestart(manager, speaker),
            onRemove: () => _confirmRemove(manager, speaker),
            removalBlockedReason: protected
                ? l10n.waitForTheCurrentModelOperationTo
                : null,
          ),
        const SizedBox(height: 20),
        const _PrivacyNote(),
      ],
    );
  }

  Future<void> _runPrimary(
    LocalModelManager manager,
    LocalModelInstallState state,
  ) async {
    if (state.busy) return;
    if (state.installed &&
        state.manifest.kind == LocalModelKind.realtime &&
        state.phase != LocalModelInstallPhase.active) {
      await _run(() => manager.activateRealtime(state.manifest.id));
      return;
    }
    if (state.installed) return;
    if (state.downloadedBytes > 0) {
      await _run(() => manager.download(state.manifest.id));
      return;
    }
    final approved = await _confirmDownload(state.manifest);
    if (approved == true) {
      await _run(() => manager.download(state.manifest.id));
    }
  }

  Future<bool?> _confirmDownload(LocalModelManifest manifest) {
    final sourceNames = manifest.artifacts
        .expand((artifact) => artifact.downloadSources)
        .map((source) => source.name)
        .toSet()
        .join(' → ');
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SettingsSheetBody(
        title: l10n.download(manifest.name),
        children: [
          const SizedBox(height: ProductMetrics.compactGap),
          Text(
            l10n.downloadSizeAboutInstalledSizeAboutUse(
              (formatBytes(manifest.downloadByteCount)).toString(),
              (formatBytes(manifest.installedByteCount)).toString(),
            ),
            style: const TextStyle(height: 1.5),
          ),
          const SizedBox(height: 10),
          Text(
            l10n.sourceVerificationExactSizeShaAndPer(
              (sourceNames.isEmpty ? l10n.bundledAssets : sourceNames)
                  .toString(),
              (manifest.downloadArtifacts.isEmpty
                      ? l10n.archive
                      : l10n.downloadFile)
                  .toString(),
            ),
            style: TextStyle(
              color: context.productColors.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 18),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: ProductMetrics.inlineGap,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                key: Key('confirm-model-download-${manifest.id}'),
                onPressed: () => Navigator.pop(context, true),
                child: Text(l10n.startDownload),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _confirmRemove(
    LocalModelManager manager,
    LocalModelInstallState state,
  ) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.delete563((state.manifest.name).toString())),
        content: Text(l10n.onlyLocalModelFilesWillBeDeleted),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: Key('confirm-model-remove-${state.manifest.id}'),
            style: FilledButton.styleFrom(
              backgroundColor: context.productColors.error,
              foregroundColor: context.productColors.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.deleteModel),
          ),
        ],
      ),
    );
    if (approved == true) {
      await _run(() => manager.remove(state.manifest.id));
    }
  }

  Future<void> _confirmRestart(
    LocalModelManager manager,
    LocalModelInstallState state,
  ) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.downloadAgain((state.manifest.name).toString())),
        content: Text(
          l10n.thisDeletesOfSavedDownloadProgressAnd(
            (formatBytes(state.downloadedBytes)).toString(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: Key('confirm-model-restart-${state.manifest.id}'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.startOver),
          ),
        ],
      ),
    );
    if (approved == true) {
      await _run(() => manager.restartDownload(state.manifest.id));
    }
  }

  Future<void> _run(Future<void> Function() operation) async {
    try {
      await operation();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(localModelFailureMessage(error))));
    }
  }
}

class _UnavailableCenter extends StatelessWidget {
  const _UnavailableCenter({required this.recording});

  final bool recording;

  @override
  Widget build(BuildContext context) => ListView(
    key: const Key('local-models-page'),
    padding: const EdgeInsets.all(24),
    children: [
      if (recording) ...[const _RecordingGuard(), const SizedBox(height: 16)],
      Text(l10n.modelCenterIsNotConnectedRecordingsAnd),
    ],
  );
}

class _LoadingCenter extends StatelessWidget {
  const _LoadingCenter({required this.error, required this.onRetry});

  final Object? error;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    if (error == null) return const Center(child: CircularProgressIndicator());
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.couldNotReadLocalModelStatusRecordings),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: Text(l10n.checkAgain)),
          ],
        ),
      ),
    );
  }
}

class _MissingSelection extends StatelessWidget {
  const _MissingSelection({required this.state});

  final LocalModelInstallState state;

  @override
  Widget build(BuildContext context) => ListTile(
    key: const Key('current-local-model'),
    contentPadding: EdgeInsets.zero,
    leading: Icon(
      Icons.info_outline_rounded,
      color: context.productColors.tertiary,
    ),
    title: Text(l10n.currentLiveTranscriptionModel(state.manifest.name)),
    subtitle: Text(l10n.localModelFilesUnavailable),
  );
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        header: true,
        child: Text(title, style: context.productSectionTitle),
      ),
      const SizedBox(height: ProductMetrics.compactGap),
      Text(
        subtitle,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: context.productColors.onSurfaceVariant,
          height: 1.45,
        ),
      ),
    ],
  );
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({
    required this.state,
    this.useLocalByDefault = false,
    required this.protected,
    required this.onPrimary,
    required this.onPause,
    required this.onVerify,
    required this.onRestart,
    required this.onRemove,
    required this.removalBlockedReason,
  });

  final LocalModelInstallState state;
  final bool useLocalByDefault;
  final bool protected;
  final VoidCallback onPrimary;
  final VoidCallback onPause;
  final VoidCallback onVerify;
  final VoidCallback onRestart;
  final VoidCallback onRemove;
  final String? removalBlockedReason;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final manifest = state.manifest;
    final downloading = state.phase == LocalModelInstallPhase.downloading;
    final processing =
        state.phase == LocalModelInstallPhase.verifying ||
        state.phase == LocalModelInstallPhase.installing ||
        state.phase == LocalModelInstallPhase.switching ||
        state.phase == LocalModelInstallPhase.removing;
    final localDefault = state.phase == LocalModelInstallPhase.active;
    final selected = localDefault && useLocalByDefault;
    final canSetDefault =
        state.installed &&
        manifest.kind == LocalModelKind.realtime &&
        !localDefault;
    final size = formatBytes(
      state.installed || manifest.bundled
          ? manifest.installedByteCount
          : manifest.downloadByteCount,
    ).replaceAll(' ', '\u00a0');
    final languages = manifest.languages.join(
      l10n.localeName.startsWith('zh') ? '、' : ', ',
    );
    final sizeLabel = manifest.bundled ? l10n.builtIn(size) : size;
    final secondary = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: context.productColors.onSurfaceVariant,
    );
    final action = TextButton(
      key: Key('primary-model-${manifest.id}'),
      onPressed: protected ? null : onPrimary,
      style: TextButton.styleFrom(
        minimumSize: const Size(
          ProductMetrics.touchTarget,
          ProductMetrics.touchTarget,
        ),
        foregroundColor: context.productColors.primary,
        padding: const EdgeInsets.symmetric(horizontal: ProductMetrics.itemGap),
      ),
      child: Text(_primaryLabel(state), textAlign: TextAlign.center),
    );
    final inlineDownload =
        !state.installed &&
        !state.busy &&
        state.downloadedBytes == 0 &&
        MediaQuery.sizeOf(context).width >= 360 &&
        MediaQuery.textScalerOf(context).scale(16) <= 20;
    return Material(
      key: Key('local-model-${manifest.id}'),
      color: context.productColors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(ProductMetrics.groupRadius),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (manifest.technicalName case final name?)
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          childrenPadding: EdgeInsets.zero,
                          shape: const Border(),
                          collapsedShape: const Border(),
                          title: Text(
                            manifest.name,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          expandedAlignment: AlignmentDirectional.centerStart,
                          children: [Text(name, style: secondary)],
                        )
                      else
                        Text(
                          manifest.name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      const SizedBox(height: ProductMetrics.compactGap),
                      Wrap(
                        spacing: ProductMetrics.inlineGap,
                        children: [
                          Text(languages, style: secondary),
                          Text(sizeLabel, style: secondary),
                        ],
                      ),
                      if (state.installed) ...[
                        const SizedBox(height: ProductMetrics.compactGap),
                        Row(
                          children: [
                            if (selected) ...[
                              Icon(
                                Icons.check_circle_outline_rounded,
                                size: ProductMetrics.iconSmall,
                                color: context.productColors.primary,
                              ),
                              const SizedBox(width: ProductMetrics.compactGap),
                            ],
                            Flexible(
                              child: Text(
                                localDefault
                                    ? l10n.onDeviceDefault
                                    : l10n.installed,
                                style: secondary?.copyWith(
                                  color: selected
                                      ? context.productColors.primary
                                      : null,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (inlineDownload) action,
                if (state.installed)
                  PopupMenuButton<String>(
                    key: Key('model-actions-${manifest.id}'),
                    tooltip: l10n.modelActions,
                    onSelected: (value) {
                      if (value == 'verify') onVerify();
                      if (value == 'remove') onRemove();
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'verify',
                        enabled: !protected,
                        child: Text(
                          protected
                              ? l10n.verifyAgainOperationInProgress
                              : l10n.verifyAgain,
                        ),
                      ),
                      PopupMenuItem(
                        value: 'remove',
                        enabled: removalBlockedReason == null,
                        child: Text(
                          removalBlockedReason == null
                              ? l10n.deleteModel
                              : l10n.deleteModel587(
                                  (removalBlockedReason).toString(),
                                ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            if (downloading ||
                state.downloadedBytes > 0 && !state.installed) ...[
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: processing ? null : state.progress,
              ),
              const SizedBox(height: 6),
              Text(
                '${formatBytes(state.downloadedBytes)} / ${formatBytes(state.totalBytes)}',
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
              if (downloading) ...[
                const SizedBox(height: 3),
                Text(
                  _downloadTransferLabel(state),
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
            if (state.message != null) ...[
              const SizedBox(height: 10),
              Text(
                state.message!,
                style: TextStyle(
                  color: state.phase == LocalModelInstallPhase.failed
                      ? context.productColors.error
                      : context.productColors.primary,
                  height: 1.4,
                ),
              ),
            ],
            if (!inlineDownload && (!state.installed || canSetDefault)) ...[
              const SizedBox(height: ProductMetrics.inlineGap),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: downloading
                    ? OutlinedButton.icon(
                        key: Key('pause-model-${manifest.id}'),
                        onPressed: onPause,
                        icon: const Icon(Icons.pause_rounded),
                        label: Text(l10n.pauseDownload),
                      )
                    : processing
                    ? FilledButton.tonalIcon(
                        onPressed: null,
                        icon: const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        label: Text(
                          state.phase == LocalModelInstallPhase.verifying
                              ? l10n.verifying
                              : state.phase == LocalModelInstallPhase.switching
                              ? l10n.switchingRealtimeModel
                              : state.phase == LocalModelInstallPhase.removing
                              ? l10n.deleting
                              : l10n.installing,
                        ),
                      )
                    : action,
              ),
            ],
            if (!state.installed &&
                !state.busy &&
                state.downloadedBytes > 0) ...[
              const SizedBox(height: 6),
              TextButton(
                key: Key('restart-model-${manifest.id}'),
                onPressed: protected ? null : onRestart,
                child: Text(l10n.deleteProgressAndStartOver),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RecordingGuard extends StatelessWidget {
  const _RecordingGuard();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: context.productColors.tertiaryContainer,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.fiber_manual_record,
          size: 18,
          color: context.productColors.tertiary,
        ),
        SizedBox(width: 9),
        Expanded(
          child: Text(
            l10n.recordingOrTranscriptionIsInProgressWait,
            style: TextStyle(
              color: context.productColors.tertiary,
              height: 1.4,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );
}

class _StatusNotice extends StatelessWidget {
  const _StatusNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: context.productColors.primaryContainer,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      children: [
        Icon(Icons.info_outline_rounded, color: context.productColors.primary),
        const SizedBox(width: 9),
        Expanded(child: Text(message)),
      ],
    ),
  );
}

class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: ProductMetrics.inlineGap),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.lock_outline_rounded,
          size: ProductMetrics.icon,
          color: context.productColors.onSurfaceVariant,
        ),
        SizedBox(width: 10),
        Expanded(
          child: Text(
            l10n.onlyModelFilesAreDownloadedRecordingsPhotos,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: context.productColors.onSurfaceVariant,
            ),
          ),
        ),
      ],
    ),
  );
}

String _primaryLabel(LocalModelInstallState state) {
  if (state.installed) return l10n.useThisModel;
  if (state.phase == LocalModelInstallPhase.paused ||
      state.downloadedBytes > 0) {
    return l10n.resumeDownload;
  }
  if (state.phase == LocalModelInstallPhase.failed) return l10n.retry;
  return l10n.download599;
}

String _downloadTransferLabel(LocalModelInstallState state) {
  final resume = state.resumedFromBytes > 0
      ? l10n.resumingFrom((formatBytes(state.resumedFromBytes)).toString())
      : '';
  final speed = state.bytesPerSecond;
  if (speed <= 0) return l10n.measuringSpeed((resume).toString());
  final remaining = (state.totalBytes - state.downloadedBytes).clamp(
    0,
    state.totalBytes,
  );
  final seconds = (remaining / speed).ceil();
  final eta = seconds < 60
      ? l10n.aboutSec((seconds).toString())
      : seconds < 3600
      ? l10n.aboutMin(((seconds / 60).ceil()).toString())
      : l10n.aboutHr(((seconds / 3600).ceil()).toString());
  return l10n.sRemaining(
    (resume).toString(),
    (formatBytes(speed.round())).toString(),
    (eta).toString(),
  );
}

String productModelName(String modelId) {
  if (modelId.isEmpty) return l10n.loading;
  if (modelId == bilingualRealtimeModelId) return l10n.localBilingualRealtime;
  if (modelId == balancedRealtimeModelId ||
      modelId.contains('zipformer-zh-int8-2025-06-30')) {
    return l10n.mandarinBalanced;
  }
  if (modelId == lightweightRealtimeModelId ||
      modelId.contains('zipformer-zh-14M')) {
    return l10n.mandarinLightweightBuiltIn;
  }
  return l10n.installedLocalModel;
}

String productModelDescription(String modelId) {
  if (modelId == bilingualRealtimeModelId) {
    return l10n.localBilingualDescription;
  }
  if (modelId == balancedRealtimeModelId ||
      modelId.contains('zipformer-zh-int8-2025-06-30')) {
    return l10n.mandarinBalancedAccuracyAndSpeedFullyOffline;
  }
  if (modelId == lightweightRealtimeModelId ||
      modelId.contains('zipformer-zh-14M')) {
    return l10n.mandarinSpeedFirstFullyOfflineTranscription;
  }
  return l10n.onDeviceTranscriptionRecordingsAreNotUploaded;
}
