import 'dart:async';

import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/session/session_transfer_gateway.dart';
import '../../domain/session/session_summary.dart';
import '../product_formatters.dart';
import '../product_theme.dart';

class SessionImportPage extends StatefulWidget {
  const SessionImportPage({super.key, required this.gateway});
  final SessionTransferGateway gateway;

  @override
  State<SessionImportPage> createState() => _SessionImportPageState();
}

class _SessionImportPageState extends State<SessionImportPage> {
  SessionImportPreview? _preview;
  SessionTransferFailure? _error;
  bool _busy = false;
  bool _committing = false;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _choose();
    });
  }

  Future<void> _choose() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _preview = null;
    });
    try {
      final preview = await widget.gateway.pickImport();
      if (mounted) setState(() => _preview = preview);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = SessionTransferFailure.from(
            error,
            SessionTransferFailure.importFile,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _commit() async {
    final preview = _preview;
    if (preview == null || _busy) return;
    setState(() {
      _busy = true;
      _committing = true;
      _error = null;
    });
    try {
      final session = await widget.gateway.commitImport(
        preview.token,
        asCopy: preview.conflict,
      );
      if (!mounted) return;
      _finished = true;
      setState(() => _busy = false);
      // Rebuild PopScope before requesting pop, including on predictive-back platforms.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop<SessionSummary>(session);
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = SessionTransferFailure.from(
            error,
            SessionTransferFailure.importFile,
          );
          _preview = null;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _committing = false;
        });
      }
    }
  }

  @override
  void dispose() {
    if (!_finished) {
      unawaited(widget.gateway.cancelImport().catchError((Object _) {}));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final preview = _preview;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.importRecording)),
        body: SafeArea(
          child: ListView(
            key: const Key('session-import-scroll'),
            padding: const EdgeInsets.all(20),
            children: [
              if (_busy) ...[
                const Center(child: CircularProgressIndicator()),
                const SizedBox(height: 12),
                Text(
                  _committing
                      ? l10n.rebuildingAndSafelySavingTheRecording
                      : l10n.chooseAFileToVerifyItsArchive,
                  textAlign: TextAlign.center,
                ),
              ] else ...[
                OutlinedButton.icon(
                  key: const Key('choose-session-import'),
                  onPressed: _choose,
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(
                    preview == null
                        ? l10n.chooseMomentAIFile
                        : l10n.chooseAnotherFile,
                  ),
                ),
                if (preview != null) ...[
                  const SizedBox(height: 16),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            preview.title,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          if (preview.conflict)
                            _ImportNotice(
                              icon: Icons.copy_outlined,
                              message: l10n.aRecordingWithThisIdAlreadyExists,
                            ),
                          if (preview.hasConfirmedGaps)
                            _ImportNotice(
                              icon: Icons.volume_off_outlined,
                              message:
                                  l10n.theOriginalRecordingHasConfirmedGapsThe,
                            ),
                          const SizedBox(height: ProductMetrics.itemGap),
                          Text(
                            l10n.startedEnded(
                              formatSessionDate(
                                preview.startedAt,
                                includeYear: true,
                              ),
                              formatSessionDate(
                                preview.stoppedAt,
                                includeYear: true,
                              ),
                            ),
                          ),
                          Text(
                            l10n.duration(
                              (formatDuration(
                                preview.durationSamples * 1000 ~/ 16000,
                              )).toString(),
                              (formatBytes(preview.archiveBytes)).toString(),
                            ),
                          ),
                          Text(
                            l10n.timelineItems(
                              (preview.timelineItemCount).toString(),
                            ),
                          ),
                          ExpansionTile(
                            key: const Key('session-import-source'),
                            tilePadding: EdgeInsets.zero,
                            shape: const Border(),
                            collapsedShape: const Border(),
                            title: Text(
                              l10n.archiveSource,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            expandedAlignment: AlignmentDirectional.centerStart,
                            children: [
                              SelectableText(
                                l10n.sourceId(preview.sessionId),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(l10n.importPreservesAudioOriginalRefinedTextAnd),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const Key('confirm-session-import'),
                    onPressed: _commit,
                    icon: const Icon(Icons.download_done_rounded),
                    label: Text(
                      preview.conflict
                          ? l10n.saveACopyAndOpen
                          : l10n.importAndOpen,
                    ),
                  ),
                ],
                TextButton(
                  key: const Key('cancel-session-import'),
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.cancel),
                ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    _error!.message,
                    style: TextStyle(color: context.productColors.error),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ImportNotice extends StatelessWidget {
  const _ImportNotice({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final color = context.productColors.tertiary;
    return Padding(
      padding: const EdgeInsets.only(top: ProductMetrics.itemGap),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: ProductMetrics.icon, color: color),
          const SizedBox(width: ProductMetrics.inlineGap),
          Expanded(
            child: Text(
              message,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
