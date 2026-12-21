import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/asr/bailian_settings.dart';
import '../../core/models/local_model_manager.dart';
import '../../core/session/session_experience_gateway.dart';
import '../../core/system/product_system_gateway.dart';
import '../../domain/session/capture_snapshot.dart';
import '../../domain/session/recovery.dart';
import '../../domain/session/session_summary.dart';
import '../ai_services.dart';
import '../app_coordinator.dart';
import '../home_preferences.dart';
import '../local_search.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/record_model_sheet.dart';
import 'bailian_settings_page.dart';
import 'records_page.dart';

class ProductHomePage extends StatefulWidget {
  const ProductHomePage({
    super.key,
    this.aiServices,
    required this.coordinator,
    required this.onOpenCapture,
    this.onImport,
    this.modelManager,
    required this.onOpenStorage,
    required this.onOpenSession,
    required this.onOpenRecovery,
    required this.onOpenPrivacy,
    required this.onOpenModels,
    required this.gateway,
    required this.preferences,
    required this.onOpenSearchHit,
    required this.onAskAi,
    required this.onShareSelection,
    this.onSelectionModeChanged,
    this.active = true,
  });

  final AiServices? aiServices;
  final AppCoordinator coordinator;
  final LocalModelManager? modelManager;
  final VoidCallback onOpenCapture;
  final VoidCallback? onImport;
  final VoidCallback onOpenStorage;
  final ValueChanged<SessionSummary> onOpenSession;
  final ValueChanged<RecoveryCandidate> onOpenRecovery;
  final VoidCallback onOpenPrivacy;
  final VoidCallback onOpenModels;
  final SessionExperienceGateway gateway;
  final HomePreferences preferences;
  final void Function(SessionSummary, SearchNavigationTarget) onOpenSearchHit;
  final bool Function(List<SessionSummary>) onAskAi;
  final Future<void> Function(List<SessionSummary>) onShareSelection;
  final ValueChanged<bool>? onSelectionModeChanged;
  final bool active;

  @override
  State<ProductHomePage> createState() => _ProductHomePageState();
}

class _ProductHomePageState extends State<ProductHomePage> {
  bool _starting = false;
  Object? _visibleStartError;

  @override
  Widget build(BuildContext context) {
    context.strings;
    return AnimatedBuilder(
      animation: widget.coordinator,
      builder: (context, _) {
        if (widget.coordinator.isLoading) {
          return const Center(child: CircularProgressIndicator());
        }
        final recording = widget.coordinator.hasActiveCapture;
        final recordLabel = widget.coordinator.capture.isUserPaused
            ? l10n.returnToRecording
            : recording
            ? l10n.keepRecording
            : l10n.startRecording;
        final candidates = widget.coordinator.recoveryCandidates;
        return ProductRecordsPage(
          aiServices: widget.aiServices,
          coordinator: widget.coordinator,
          gateway: widget.gateway,
          preferences: widget.preferences,
          active: widget.active,
          onOpenSession: widget.onOpenSession,
          onOpenSearchHit: widget.onOpenSearchHit,
          onAskAi: widget.onAskAi,
          onShareSelection: widget.onShareSelection,
          onSelectionModeChanged: widget.onSelectionModeChanged,
          onImport: widget.onImport,
          recordLabel: recordLabel,
          recordIcon: recording
              ? (widget.coordinator.capture.isUserPaused
                    ? Icons.pause_rounded
                    : Icons.graphic_eq_rounded)
              : Icons.mic_rounded,
          onRecord:
              _starting ||
                  widget.coordinator.isBusy ||
                  widget.coordinator.requestingPermission
              ? null
              : recording
              ? widget.onOpenCapture
              : () => _beginRecording(context),
          notices: [
            if (widget.coordinator.error != null &&
                widget.coordinator.error is! ProductPermissionException)
              _ErrorBanner(
                onRetry: widget.coordinator.refresh,
                onDismiss: widget.coordinator.clearError,
              ),
            if (!recording && candidates.isNotEmpty)
              _RecoveryCard(
                candidate: candidates.first,
                busy: widget.coordinator.isBusy,
                additionalCount: candidates.length - 1,
                onRecover: () => _chooseRecovery(context, candidates),
              ),
            if (recording)
              _ActiveCaptureCard(
                snapshot: widget.coordinator.capture,
                onTap: widget.onOpenCapture,
              ),
          ],
        );
      },
    );
  }

  Future<void> _chooseRecovery(
    BuildContext context,
    List<RecoveryCandidate> candidates,
  ) async {
    if (candidates.length == 1) {
      widget.onOpenRecovery(candidates.first);
      return;
    }
    final selected = await showModalBottomSheet<RecoveryCandidate>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(
                l10n.unfinishedRecordingFound,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            for (final draft in candidates)
              ListTile(
                title: Text(
                  draft.title.isEmpty ? l10n.untitledRecording : draft.title,
                ),
                subtitle: Text(
                  [
                    if (draft.startedAt != null)
                      formatSessionDate(draft.startedAt!),
                    formatDuration(draft.committedMs),
                  ].join(' · '),
                ),
                onTap: () => Navigator.pop(context, draft),
              ),
          ],
        ),
      ),
    );
    if (context.mounted && selected != null) widget.onOpenRecovery(selected);
  }

  bool get _canStartHere =>
      mounted && widget.active && ModalRoute.of(context)?.isCurrent != false;

  Future<void> _beginRecording(BuildContext context) async {
    if (_starting) return;
    // A persistent permission action must not follow a successful retry
    // onto the live recording screen. Leave other notifications alone.
    if (_visibleStartError != null) {
      _visibleStartError = null;
      ScaffoldMessenger.of(context).removeCurrentSnackBar();
    }
    setState(() => _starting = true);
    try {
      await _chooseRecordingMode(context);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<bool?> _confirmCloud(
    BuildContext context,
    BailianConnection? target, {
    required bool allowLocal,
  }) async {
    final info = target == null
        ? null
        : BailianEndpointInfo.parse(target.endpoint.toString());
    final settings = widget.coordinator.bailian?.settings;
    final owner = settings?.accounts
        .where((a) => a.id == target?.serviceId)
        .firstOrNull;
    final accountName = owner == null
        ? target?.serviceName
        : settings!.accountLabel(owner);
    var remember = false;
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) {
        final s = context.strings;
        final muted = Theme.of(context).textTheme.bodySmall?.copyWith(
          color: context.productColors.onSurfaceVariant,
        );
        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(ProductMetrics.gutter),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  target == null
                      ? s.liveSpeechDefault
                      : s.confirmBailianRecording,
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                tooltip: s.close,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (target == null)
                Text(s.speechStorageError)
              else ...[
                Text(s.speechCloudScope),
                const SizedBox(height: ProductMetrics.itemGap),
                if (accountName != null &&
                    accountName.isNotEmpty &&
                    accountName != target.endpoint.host)
                  Text(accountName, style: muted),
                Text(
                  bailianModelLabel(target.modelId, s, alias: target.alias),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(target.modelId, style: muted),
                if (info != null)
                  Text(bailianAddressLabel(info, s), style: muted),
                Text(
                  target.endpoint.host.replaceAll('.', '.\u200b'),
                  semanticsLabel: target.endpoint.host,
                  style: muted,
                ),
                if (allowLocal && !target.temporarySelection)
                  StatefulBuilder(
                    builder: (context, update) => CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(s.speechRememberConsent),
                      value: remember,
                      onChanged: (value) =>
                          update(() => remember = value == true),
                    ),
                  ),
              ],
            ],
          ),
          actions: [
            SizedBox(
              width: double.maxFinite,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (target != null)
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(s.recordConfirmCloudStart),
                    ),
                  if (allowLocal)
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(s.localRecordOption),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (choice == true && remember && target != null && settings != null) {
      try {
        await settings.rememberRecordingConsent(target);
      } on BailianConfirmationChanged {
        rethrow;
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.strings.speechReminderSaveFailed)),
          );
        }
      }
    }
    return choice;
  }

  Future<void> _chooseRecordingMode(BuildContext context) async {
    if (!widget.coordinator.storage.canStartRecording) {
      final openStorage = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.notEnoughStorageToStart),
          content: Text(
            l10n.thisDeviceHasFreeAtLeastIs(
              (formatBytes(
                widget.coordinator.storage.availableBytes,
              )).toString(),
              (formatBytes(
                widget.coordinator.storage.minimumRequiredBytes,
              )).toString(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.later),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.storageManagement),
            ),
          ],
        ),
      );
      if (context.mounted && openStorage == true) widget.onOpenStorage();
      return;
    }

    try {
      final speech = widget.coordinator.bailian?.settings;
      BailianConnection? confirmed;
      if (speech != null && (speech.enabled || speech.loadFailed)) {
        final target = speech.loadFailed ? null : speech.connection;
        final choice = target != null && speech.hasRememberedConsent
            ? true
            : await _confirmCloud(context, target, allowLocal: true);
        if (choice == null || !context.mounted || !_canStartHere) return;
        if (choice) confirmed = target;
      }
      var recordingOnly = false;
      final manager = widget.modelManager;
      if (confirmed == null && manager != null) {
        final missing = await manager.missingSelectedRealtimeModel();
        if (!_canStartHere || !context.mounted) return;
        if (widget.coordinator.isModelOperationActive) {
          throw StateError(l10n.aLocalModelTaskIsRunningWait);
        }
        if (missing != null) {
          final choice = await showModalBottomSheet<MissingModelRecordingChoice>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            showDragHandle: true,
            builder: (_) => RecordModelSheet(
              manager: manager,
              model: missing,
              speech: speech,
              confirmBailian: speech == null
                  ? null
                  : (sheet) async {
                      var target = speech.loadFailed ? null : speech.connection;
                      if (target == null) {
                        await Navigator.of(sheet).push(
                          MaterialPageRoute<void>(
                            builder: (_) => BailianSettingsPage(
                              settings: speech,
                              connectionOnly: true,
                            ),
                          ),
                        );
                        return false;
                      }
                      final choices = [
                        for (final account in speech.accounts)
                          for (final model in account.models)
                            (
                              account.target(model, temporary: true),
                              speech.accountLabel(account),
                            ),
                      ];
                      if (choices.length > 1) {
                        target = await showModalBottomSheet<BailianConnection>(
                          context: sheet,
                          showDragHandle: true,
                          useSafeArea: true,
                          builder: (picker) => ListView(
                            shrinkWrap: true,
                            children: [
                              for (final (c, label) in choices)
                                ListTile(
                                  key: ValueKey(
                                    'temporary-${c.serviceId}-${c.profileId}',
                                  ),
                                  title: Text(
                                    bailianModelLabel(
                                      c.modelId,
                                      l10n,
                                      alias: c.alias,
                                    ),
                                  ),
                                  subtitle: Text(
                                    [
                                      bailianModelHint(c.modelId, l10n),
                                      if (label != c.endpoint.host) label,
                                      c.endpoint.host,
                                    ].join(' · '),
                                  ),
                                  onTap: () => Navigator.pop(picker, c),
                                ),
                            ],
                          ),
                        );
                        if (target == null || !sheet.mounted) return false;
                      }
                      if (await _confirmCloud(
                            sheet,
                            target,
                            allowLocal: false,
                          ) !=
                          true) {
                        return false;
                      }
                      confirmed = target;
                      return true;
                    },
            ),
          );
          if (choice == null || !_canStartHere) return;
          recordingOnly = choice == MissingModelRecordingChoice.audioOnly;
          if (choice == MissingModelRecordingChoice.realtime &&
              (manager.snapshot.activeRealtimeModelId != missing.manifest.id ||
                  await manager.missingSelectedRealtimeModel() != null)) {
            return;
          }
        }
      }
      if (!_canStartHere || widget.coordinator.hasActiveCapture) return;
      await widget.coordinator.startRecording(
        defaultSessionTitle(DateTime.now()),
        confirmedConnection: confirmed,
        recordingOnly: recordingOnly,
      );
      if (_canStartHere && widget.coordinator.hasActiveCapture) {
        widget.onOpenCapture();
      }
    } catch (error) {
      if (!context.mounted) return;
      final modelBusy = widget.coordinator.isModelOperationActive;
      final permissionError = error is ProductPermissionException
          ? error
          : null;
      final notice = Object();
      final controller = ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          onVisible: () => _visibleStartError = notice,
          persist: false,
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
          content: Text(
            modelBusy
                ? l10n.aModelIsDownloadingVerifyingInstallingOr748
                : error is BailianConfirmationChanged
                ? l10n.recordBailianTargetChanged
                : permissionError?.message ??
                      switch (error) {
                        UnsupportedError() =>
                          l10n.recordingIsNotSupportedOnThisDevice,
                        PlatformException(details: 'audio_input_unavailable') =>
                          l10n.recordAudioInputUnavailable,
                        _ => l10n.couldNotStartRecordingTryAgainShortly,
                      },
          ),
          action: modelBusy
              ? SnackBarAction(
                  label: l10n.viewModels,
                  onPressed: widget.onOpenModels,
                )
              : permissionError != null
              ? SnackBarAction(
                  label: l10n.viewPermissions,
                  onPressed: widget.onOpenPrivacy,
                )
              : null,
        ),
      );
      unawaited(
        controller.closed.then((_) {
          if (identical(_visibleStartError, notice)) _visibleStartError = null;
        }),
      );
    }
  }
}

class _ActiveCaptureCard extends StatelessWidget {
  const _ActiveCaptureCard({required this.snapshot, required this.onTap});

  final CaptureSnapshot snapshot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final colors = context.productColors;
    final interrupted = snapshot.state == 'interrupted';
    final status = switch (snapshot.state) {
      'recording' => strings.recording519,
      'paused' => strings.recordingPaused,
      'interrupted' => strings.recordingInterrupted,
      _ => sessionStatusLabel(SessionStatus.fromWireValue(snapshot.state)),
    };
    final icon = interrupted
        ? Icons.warning_amber_rounded
        : snapshot.isUserPaused
        ? Icons.pause_circle_outline_rounded
        : Icons.fiber_manual_record;
    return Material(
      color: interrupted
          ? colors.tertiaryContainer
          : colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(ProductMetrics.controlRadius),
      child: InkWell(
        key: const Key('home-active-recording'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(ProductMetrics.controlRadius),
        child: Container(
          constraints: const BoxConstraints(
            minHeight: ProductMetrics.touchTarget,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: ProductMetrics.gutter,
            vertical: ProductMetrics.itemGap,
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: ProductMetrics.iconSmall,
                color: interrupted
                    ? colors.tertiary
                    : snapshot.isUserPaused
                    ? colors.primary
                    : colors.error,
              ),
              const SizedBox(width: ProductMetrics.inlineGap),
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: ProductMetrics.itemGap,
                  children: [
                    Text(
                      status,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      formatDuration(snapshot.capturedMs),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: ProductMetrics.icon,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecoveryCard extends StatelessWidget {
  const _RecoveryCard({
    required this.candidate,
    required this.busy,
    required this.onRecover,
    required this.additionalCount,
  });

  final RecoveryCandidate candidate;
  final bool busy;
  final VoidCallback onRecover;
  final int additionalCount;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Card(
      color: context.productColors.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(Icons.restore_rounded, color: context.productColors.tertiary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.unfinishedRecordingFound,
                    style: context.productSectionTitle,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    l10n.preserved762(
                      (formatDuration(candidate.committedMs)).toString(),
                      (additionalCount > 0
                              ? l10n.more((additionalCount).toString())
                              : '')
                          .toString(),
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.tonal(
              onPressed: busy ? null : onRecover,
              child: Text(l10n.viewAndRecover),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.onRetry, required this.onDismiss});

  final VoidCallback onRetry;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Material(
      color: context.productColors.tertiaryContainer,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          children: [
            Icon(
              Icons.sync_problem_rounded,
              color: context.productColors.tertiary,
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(l10n.someLocalDataCouldNotBeRead)),
            TextButton(onPressed: onRetry, child: Text(l10n.retry)),
            IconButton(
              onPressed: onDismiss,
              icon: const Icon(Icons.close),
              tooltip: l10n.close,
            ),
          ],
        ),
      ),
    );
  }
}
