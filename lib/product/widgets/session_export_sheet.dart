import 'package:flutter/material.dart';

import '../../core/session/session_transfer_gateway.dart';
import '../../domain/session/session_export_result.dart';
import '../../l10n/app_localization.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../session_detail_controller.dart';
import 'record_gap_notice.dart';

class SessionExportSheet extends StatelessWidget {
  const SessionExportSheet({super.key, required this.controller});

  final SessionDetailController controller;

  Future<void> _confirmShare(
    BuildContext context,
    SessionShareFormat format,
    String label,
  ) async {
    final session = controller.session;
    final scope = switch (format) {
      SessionShareFormat.text ||
      SessionShareFormat.markdown => l10n.shareRecordTextScope,
      SessionShareFormat.audio => l10n.shareRecordAudioScope,
      SessionShareFormat.original => l10n.shareRecordOriginalScope,
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(l10n.shareRecordConfirm),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                final title = controller.session.title;
                return Text(title.isEmpty ? l10n.untitledRecording : title);
              },
            ),
            Text(
              format == SessionShareFormat.original
                  ? session.originalAudioName
                  : label,
            ),
            const SizedBox(height: 12),
            Text(scope),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('confirm-share-record'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.shareRecordConfirm),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await controller.shareStandalone(format);
    }
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final result = controller.exportResult;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.shareAndExport,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: ProductMetrics.inlineGap),
              Text(
                l10n.textSharingUsesValidRefinedTextWhen,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: context.productColors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: ProductMetrics.gutter),
              LayoutBuilder(
                builder: (context, constraints) {
                  final formats = {
                    SessionShareFormat.text: l10n.plainTextTxt,
                    SessionShareFormat.markdown: 'Markdown',
                    SessionShareFormat.audio: l10n.continuousWav,
                    if (controller.session.originalAudioName.isNotEmpty)
                      SessionShareFormat.original: l10n.shareImportedOriginal,
                  };
                  const gap = ProductMetrics.inlineGap;
                  final width = constraints.maxWidth;
                  final half = (width - gap) / 2;
                  final singleColumn =
                      half < MediaQuery.textScalerOf(context).scale(130);
                  final busy = controller.sharing || controller.exporting;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final entry in formats.entries)
                        SizedBox(
                          width: singleColumn ? width : half,
                          child: OutlinedButton(
                            key: Key('share-session-${entry.key.name}'),
                            onPressed: busy
                                ? null
                                : () => _confirmShare(
                                    context,
                                    entry.key,
                                    entry.value,
                                  ),
                            child: Text(
                              entry.value,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      SizedBox(
                        width: singleColumn || formats.length.isEven
                            ? width
                            : half,
                        child: OutlinedButton.icon(
                          key: const Key('copy-session-text'),
                          onPressed: busy ? null : controller.copyFullText,
                          icon: const Icon(
                            Icons.copy_rounded,
                            size: ProductMetrics.icon,
                          ),
                          label: Text(l10n.copyFullText),
                        ),
                      ),
                    ],
                  );
                },
              ),
              if (controller.exportNotice != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    controller.exportNotice!,
                    key: const Key('session-copy-notice'),
                    semanticsLabel: controller.exportNotice,
                  ),
                ),
              if (controller.session.showAudioGapWarning)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: RecordGapNotice(
                    l10n.thisRecordingHasGapsTextExportsInclude,
                  ),
                ),
              if (controller.sharing) const LinearProgressIndicator(),
              const Divider(height: 32),
              Text(
                l10n.completeRecording,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                controller.session.isAudioImport
                    ? l10n.audioImportArchiveContents
                    : l10n.momentaiIncludesRefinedAndOriginalTranscriptsSpeaker,
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 20),
              if (controller.exporting)
                Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Column(
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text(l10n.creatingAndVerifyingExport),
                      ],
                    ),
                  ),
                )
              else if (result != null) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        _ExportRow(
                          label: l10n.exportSize,
                          value: formatBytes(result.archiveByteCount),
                        ),
                        const Divider(height: 22),
                        _ExportRow(
                          label: l10n.timeline,
                          value: l10n.items(
                            (result.timelineItemCount).toString(),
                          ),
                        ),
                        const Divider(height: 22),
                        _ExportRow(
                          label: l10n.transcript,
                          value: l10n.entries(
                            (result.transcriptCount).toString(),
                          ),
                        ),
                        const Divider(height: 22),
                        _ExportRow(
                          label: l10n.text,
                          value: _exportTextLabel(result),
                        ),
                        const Divider(height: 22),
                        _ExportRow(
                          label: l10n.images,
                          value: l10n.photos((result.imageCount).toString()),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'SHA-256 ${_shortHash(result.archiveSha256)}',
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('share-product-export'),
                    onPressed: controller.sharing
                        ? null
                        : controller.shareExport,
                    icon: controller.sharing
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.ios_share_rounded),
                    label: Text(
                      controller.sharing
                          ? l10n.openingShareSheet
                          : l10n.shareMomentAI,
                    ),
                  ),
                ),
              ] else if (controller.exportError !=
                  SessionTransferFailure.audioBoundary)
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('generate-product-export'),
                    onPressed: controller.sharing
                        ? null
                        : controller.generateExport,
                    icon: const Icon(Icons.archive_outlined),
                    label: Text(l10n.createExport),
                  ),
                ),
              if (controller.exportError != null) ...[
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    controller.exportError!.message,
                    style: TextStyle(color: context.productColors.error),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  static String _shortHash(String value) => value.length <= 16
      ? value
      : '${value.substring(0, 8)}…${value.substring(value.length - 8)}';

  static String _exportTextLabel(SessionExportResult result) {
    if (result.canonicalTextLayer == 'refined') {
      final fallback = result.fallbackTranscriptCount;
      return fallback == 0
          ? l10n.refinedSegments((result.refinedTranscriptCount).toString())
          : l10n.refinedOriginal(
              (result.refinedTranscriptCount).toString(),
              (fallback).toString(),
            );
    }
    return l10n.originalTranscript;
  }
}

class _ExportRow extends StatelessWidget {
  const _ExportRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Row(
      children: [
        Expanded(child: Text(label)),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
      ],
    );
  }
}
