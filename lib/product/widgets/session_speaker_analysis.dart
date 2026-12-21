import 'dart:async';

import 'package:flutter/material.dart';

import '../../domain/speaker/speaker_diarization.dart';
import '../../l10n/app_localization.dart';
import '../product_theme.dart';
import '../session_detail_controller.dart';
import '../speaker_localization.dart';
import 'dialog_destructive_action.dart';

Future<void> showSessionSpeakerAnalysis(
  BuildContext context, {
  required SessionDetailController controller,
  required Listenable activity,
  required bool Function() canAnalyze,
  required Future<void> Function(String speakerId) onEdit,
  Future<void> Function()? onInstall,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (sheetContext) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: ListenableBuilder(
        listenable: Listenable.merge([controller, activity]),
        builder: (_, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SpeakerDiarizationPanel(
              snapshot: controller.speakerDiarization,
              loading: controller.loadingSpeakerDiarization,
              busy: controller.speakerDiarizationBusy,
              canAnalyze: canAnalyze(),
              onAnalyze: () => _chooseSpeakerAnalysisMode(
                context,
                controller,
                rebuild: false,
              ),
              onCancel: controller.cancelSpeakerAnalysis,
              onInstall: onInstall,
              onRebuild: () => _chooseSpeakerAnalysisMode(
                context,
                controller,
                rebuild: true,
              ),
              onDelete: () => _confirmDeleteSpeakerResult(context, controller),
              onEdit: onEdit,
              onUndo: () => _undoSpeakerEdit(controller),
              editError: controller.speakerEditError?.message,
            ),
            if (controller.speakerAnalysisWasCancelled)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    l10n.speakerReviewCancelled,
                    style: Theme.of(sheetContext).textTheme.bodySmall,
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  ),
);

Future<void> _undoSpeakerEdit(SessionDetailController controller) async {
  final document = controller.speakerDiarization.document;
  if (document != null) {
    await controller.editSpeakers(document, const SpeakerEdit.undo());
  }
}

Future<void> _confirmDeleteSpeakerResult(
  BuildContext context,
  SessionDetailController controller,
) async {
  final approved = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(l10n.deleteSpeakerAnalysisResults),
      content: Text(l10n.analysisLabelsNamesMergesAndUndoHistory),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.cancel),
        ),
        DialogDestructiveAction(
          key: const Key('confirm-delete-speaker-result'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.deleteResults),
        ),
      ],
    ),
  );
  if (approved == true) await controller.deleteSpeakerDiarization();
}

Future<void> _chooseSpeakerAnalysisMode(
  BuildContext context,
  SessionDetailController controller, {
  required bool rebuild,
}) async {
  final snapshot = controller.speakerDiarization;
  final selected = await showModalBottomSheet<_SpeakerAnalysisChoice>(
    context: context,
    backgroundColor: context.productColors.surface,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _SpeakerAnalysisSheet(
      initialSpeakerCount:
          snapshot.document?.requestedSpeakerCount ??
          snapshot.requestedSpeakerCount,
      rebuilding: rebuild,
      replacesEdits:
          snapshot.document?.hasUserEdits == true ||
          snapshot.document?.canUndoEdit == true,
    ),
  );
  if (!context.mounted || selected == null) return;
  if (rebuild) {
    await controller.rebuildSpeakerDiarization(
      requestedSpeakerCount: selected.requestedSpeakerCount,
    );
  } else {
    await controller.analyzeSpeakers(
      requestedSpeakerCount: selected.requestedSpeakerCount,
    );
  }
}

class _SpeakerDiarizationPanel extends StatelessWidget {
  const _SpeakerDiarizationPanel({
    required this.snapshot,
    required this.loading,
    required this.busy,
    required this.canAnalyze,
    required this.onAnalyze,
    required this.onCancel,
    required this.onRebuild,
    required this.onDelete,
    required this.onEdit,
    required this.onUndo,
    this.editError,
    this.onInstall,
  });

  final SpeakerDiarizationSnapshot snapshot;
  final bool loading;
  final bool busy;
  final bool canAnalyze;
  final Future<void> Function() onAnalyze;
  final VoidCallback onCancel;
  final Future<void> Function() onRebuild;
  final Future<void> Function() onDelete;
  final Future<void> Function(String speakerId) onEdit;
  final Future<void> Function() onUndo;
  final String? editError;
  final Future<void> Function()? onInstall;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final document = snapshot.document;
    final processing =
        busy || snapshot.status == SpeakerDiarizationStatus.processing;
    final modelMissing = snapshot.issue == SpeakerIssue.missingModel;
    final issue = snapshot.issue?.message;
    if (document == null && !loading && !processing && issue == null) {
      return Card(
        key: const Key('speaker-diarization-panel'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final summary = Row(
                children: [
                  Icon(
                    Icons.record_voice_over_rounded,
                    color: context.productColors.primary,
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.speakerAnalysis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.distinguishSpeakersInTheRecording,
                          style: TextStyle(
                            color: context.productColors.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
              final action = OutlinedButton(
                key: const Key('analyze-speakers'),
                onPressed: canAnalyze ? () => unawaited(onAnalyze()) : null,
                child: Text(l10n.analyze),
              );
              if (constraints.maxWidth < 320 ||
                  MediaQuery.textScalerOf(context).scale(12) > 16) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    summary,
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerRight, child: action),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: summary),
                  const SizedBox(width: 8),
                  action,
                ],
              );
            },
          ),
        ),
      );
    }
    return Card(
      key: const Key('speaker-diarization-panel'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: context.productColors.primaryContainer,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    Icons.record_voice_over_rounded,
                    color: context.productColors.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        document == null
                            ? l10n.speakerAnalysis
                            : l10n.speakerAnalysisSpeakers(
                                (document.speakerCount).toString(),
                              ),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        document?.hasUserEdits == true
                            ? l10n.manuallyAdjustedAppliesOnlyToThisRecording
                            : document?.requestedSpeakerCount == null
                            ? l10n.localAnalysisAutomaticCountNoIdentityRecognition
                            : l10n.localAnalysisSpeakersSpecified(
                                (document!.requestedSpeakerCount).toString(),
                              ),
                        style: TextStyle(
                          color: context.productColors.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (document != null && !processing)
                  PopupMenuButton<String>(
                    key: const Key('speaker-result-actions'),
                    tooltip: l10n.speakerAnalysisActions,
                    onSelected: (value) {
                      if (value == 'rebuild') unawaited(onRebuild());
                      if (value == 'delete') unawaited(onDelete());
                      if (value == 'undo') unawaited(onUndo());
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'rebuild',
                        enabled: canAnalyze,
                        child: Text(l10n.analyzeAgain),
                      ),
                      PopupMenuItem(
                        key: const Key('undo-speaker-edit'),
                        value: 'undo',
                        enabled: document.canUndoEdit,
                        child: Text(l10n.undoLastChange),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        enabled: canAnalyze,
                        child: Text(l10n.deleteResults),
                      ),
                    ],
                  ),
              ],
            ),
            if (loading || processing) ...[
              const SizedBox(height: 13),
              const LinearProgressIndicator(),
              const SizedBox(height: 8),
              Text(
                snapshot.cancelling
                    ? l10n.speakerReviewCancelling
                    : loading
                    ? l10n.loadingLocalResults
                    : snapshot.status != SpeakerDiarizationStatus.processing
                    ? l10n.savingSpeakerResults
                    : snapshot.progressMessage != null
                    ? '${snapshot.progressMessage}\n${l10n.speakerAnalysisLifecycleHint}'
                    : snapshot.requestedSpeakerCount == null
                    ? l10n.analyzingProcessingContinuesIfYouLeaveThis
                    : l10n.analyzingWithSpeakersProcessingContinuesIfYou(
                        (snapshot.requestedSpeakerCount).toString(),
                      ),
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
              if (snapshot.status == SpeakerDiarizationStatus.processing)
                TextButton(
                  key: const Key('cancel-speaker-analysis'),
                  onPressed: snapshot.cancelling ? null : onCancel,
                  child: Text(l10n.cancel),
                ),
            ] else if (document != null) ...[
              if (editError != null) ...[
                const SizedBox(height: 10),
                Text(
                  editError!,
                  key: const Key('speaker-edit-error'),
                  style: TextStyle(color: context.productColors.error),
                ),
              ],
              if (issue != null) ...[
                const SizedBox(height: 10),
                Text(
                  l10n.theSpeakerOperationDidNotFinishPrevious(issue),
                  key: const Key('speaker-rebuild-error'),
                  style: TextStyle(color: context.productColors.error),
                ),
              ],
              if (document.requestedSpeakerCount != null &&
                  document.detectedSpeakerCount !=
                      document.requestedSpeakerCount) ...[
                const SizedBox(height: 10),
                Text(
                  l10n.theNumberOfDistinguishableSpeakersDiffersFrom,
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final speakerId in document.speakerIds)
                    ActionChip(
                      key: Key('edit-$speakerId'),
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.edit_outlined, size: 15),
                      label: Text(localizedSpeakerName(document, speakerId)),
                      onPressed: () => unawaited(onEdit(speakerId)),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                key: const Key('correct-speaker-count'),
                onPressed: canAnalyze ? () => unawaited(onRebuild()) : null,
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: Text(l10n.wrongCountAnalyzeAgainWithTheActual),
              ),
            ] else ...[
              const SizedBox(height: 11),
              Text(
                issue ?? l10n.distinguishSpeakersAndSeeTheirContributionsOn,
                style: TextStyle(
                  color: snapshot.status == SpeakerDiarizationStatus.failed
                      ? context.productColors.error
                      : context.productColors.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 11),
              OutlinedButton.icon(
                key: Key(
                  modelMissing
                      ? 'install-speaker-diarization-model'
                      : 'analyze-speakers',
                ),
                onPressed: !canAnalyze
                    ? null
                    : modelMissing && onInstall != null
                    ? () => unawaited(onInstall!())
                    : () => unawaited(onAnalyze()),
                icon: Icon(
                  modelMissing
                      ? Icons.download_rounded
                      : Icons.graphic_eq_rounded,
                ),
                label: Text(modelMissing ? l10n.openModelCenter : l10n.analyze),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SpeakerAnalysisChoice {
  const _SpeakerAnalysisChoice(this.requestedSpeakerCount);

  final int? requestedSpeakerCount;
}

class _SpeakerAnalysisSheet extends StatefulWidget {
  const _SpeakerAnalysisSheet({
    required this.initialSpeakerCount,
    required this.rebuilding,
    this.replacesEdits = false,
  });

  final int? initialSpeakerCount;
  final bool rebuilding;
  final bool replacesEdits;

  @override
  State<_SpeakerAnalysisSheet> createState() => _SpeakerAnalysisSheetState();
}

class _SpeakerAnalysisSheetState extends State<_SpeakerAnalysisSheet> {
  int? _speakerCount;
  bool _choosingCount = false;

  @override
  void initState() {
    super.initState();
    _speakerCount = widget.initialSpeakerCount;
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      widget.rebuilding
                          ? l10n.analyzeSpeakersAgain
                          : l10n.speakerAnalysis,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.distinguishDifferentSpeakersInTheRecording,
                      style: TextStyle(
                        color: context.productColors.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 18),
                    _countSelector(context),
                    const SizedBox(height: 14),
                    Text(
                      widget.replacesEdits
                          ? l10n.successfulAnalysisWillReplaceCurrentNamesMerges
                          : l10n.analysisDoesNotChangeAudioOrText,
                      key: widget.replacesEdits
                          ? const Key('speaker-rebuild-replaces-edits')
                          : null,
                      style: TextStyle(
                        color: widget.replacesEdits
                            ? context.productColors.error
                            : context.productColors.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
              child: FilledButton.icon(
                key: const Key('confirm-speaker-analysis'),
                onPressed: () => Navigator.pop(
                  context,
                  _SpeakerAnalysisChoice(_speakerCount),
                ),
                icon: const Icon(Icons.graphic_eq_rounded),
                label: Text(
                  widget.rebuilding
                      ? l10n.replaceAnalysisResults
                      : l10n.analyze,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _countSelector(BuildContext context) {
    return Material(
      color: context.productColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: context.productColors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            expanded: _choosingCount,
            child: InkWell(
              key: const Key('speaker-count-selector'),
              onTap: () => setState(() => _choosingCount = !_choosingCount),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Icon(
                      Icons.people_outline_rounded,
                      color: context.productColors.primary,
                      size: 22,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.speakerCount,
                            style: TextStyle(
                              color: context.productColors.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _speakerCount == null
                                ? l10n.automatic
                                : l10n.speakers((_speakerCount).toString()),
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      _choosingCount
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      color: context.productColors.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_choosingCount)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  _countOption(null, l10n.automaticChooseWhenUnsure),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final columns =
                          (constraints.maxWidth /
                                  (64 *
                                      MediaQuery.textScalerOf(
                                        context,
                                      ).scale(1)))
                              .floor()
                              .clamp(2, 4);
                      final width =
                          (constraints.maxWidth - (columns - 1) * 8) / columns;
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (
                            var count = 1;
                            count <= maximumRequestedSpeakerCount;
                            count++
                          )
                            SizedBox(
                              width: width,
                              child: _countOption(
                                count,
                                l10n.speakers((count).toString()),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _countOption(int? count, String label) {
    final selected = _speakerCount == count;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? context.productColors.primaryContainer
            : context.productColors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected
                ? context.productColors.primary
                : context.productColors.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key(
            count == null ? 'speaker-count-auto' : 'speaker-count-$count',
          ),
          onTap: () => setState(() {
            _speakerCount = count;
            _choosingCount = false;
          }),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: selected
                      ? context.productColors.primary
                      : context.productColors.onSurface,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 14,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
