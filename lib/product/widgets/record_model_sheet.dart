import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/asr/bailian_settings.dart';
import '../../core/models/local_model_manager.dart';
import '../pages/local_models_page.dart';
import '../product_formatters.dart';

enum MissingModelRecordingChoice { realtime, audioOnly, bailian }

class RecordModelSheet extends StatefulWidget {
  const RecordModelSheet({
    super.key,
    required this.manager,
    required this.model,
    this.confirmBailian,
    this.speech,
  });

  final Future<bool> Function(BuildContext)? confirmBailian;
  final BailianSettings? speech;
  final LocalModelManager manager;
  final LocalModelInstallState model;

  @override
  State<RecordModelSheet> createState() => _RecordModelSheetState();
}

class _RecordModelSheetState extends State<RecordModelSheet> {
  bool _working = false;
  bool _ready = false;
  String? _error;

  Future<void> _prepareModel() async {
    if (_working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    final model = widget.model.manifest;
    try {
      if (model.downloadable) await widget.manager.download(model.id);
      final missing = await widget.manager.missingSelectedRealtimeModel();
      if (!mounted) return;
      setState(() {
        _ready =
            missing == null &&
            widget.manager.snapshot.activeRealtimeModelId == model.id;
        if (!_ready && missing?.phase != LocalModelInstallPhase.paused) {
          _error = l10n.recordModelRepairFailed;
        }
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is LocalModelOperationException
              ? error.message
              : l10n.recordModelRepairFailed,
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    return AnimatedBuilder(
      animation: Listenable.merge([widget.manager, widget.speech]),
      builder: (context, _) {
        final model = widget.model.manifest;
        final state =
            widget.manager.snapshot.stateFor(model.id) ?? widget.model;
        final downloading = state.phase == LocalModelInstallPhase.downloading;
        final busy = _working || state.busy;
        final phaseLabel = switch (state.phase) {
          LocalModelInstallPhase.verifying => strings.verifying,
          LocalModelInstallPhase.installing => strings.installing,
          LocalModelInstallPhase.downloading =>
            '${formatBytes(state.downloadedBytes)} / ${formatBytes(state.totalBytes)}',
          _ => strings.recordModelPreparing,
        };
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            key: const Key('record-model-missing'),
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _ready
                      ? productModelName(model.id)
                      : strings.recordModelNeeded,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                if (_ready)
                  Text(strings.recordModelReady)
                else ...[
                  Text(
                    productModelName(model.id),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (model.downloadable)
                    Text(
                      strings.recordModelSize(
                        formatBytes(model.downloadByteCount),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Text(strings.recordOnlyLater),
                ],
                if (busy) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: downloading ? state.progress : null,
                    semanticsLabel: phaseLabel,
                  ),
                  const SizedBox(height: 6),
                  Text(phaseLabel),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                if (_ready)
                  FilledButton(
                    key: const Key('record-model-start'),
                    onPressed: () => Navigator.pop(
                      context,
                      MissingModelRecordingChoice.realtime,
                    ),
                    child: Text(strings.startRecording),
                  )
                else if (downloading)
                  OutlinedButton(
                    onPressed: () => widget.manager.pause(model.id),
                    child: Text(strings.pauseDownload),
                  )
                else
                  FilledButton(
                    key: const Key('record-model-download'),
                    onPressed: busy ? null : _prepareModel,
                    child: Text(
                      !model.downloadable
                          ? strings.recordModelRepair
                          : state.phase == LocalModelInstallPhase.paused
                          ? strings.resumeDownload
                          : strings.recordModelDownload,
                    ),
                  ),
                if (!_ready && !busy) ...[
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: const Key('record-model-audio-only'),
                    onPressed: () => Navigator.pop(
                      context,
                      MissingModelRecordingChoice.audioOnly,
                    ),
                    child: Text(strings.recordOnlyOnce),
                  ),
                ],
                if (!_ready && !busy && widget.confirmBailian != null)
                  TextButton.icon(
                    key: const Key('record-model-bailian'),
                    icon: const Icon(Icons.cloud_outlined),
                    label: Text(
                      widget.speech?.connection == null ||
                              widget.speech!.loadFailed
                          ? strings.recordSetupBailian
                          : strings.recordModelBailianOnce,
                    ),
                    onPressed: () async {
                      final confirmed = await widget.confirmBailian!(context);
                      if (confirmed && context.mounted) {
                        Navigator.pop(
                          context,
                          MissingModelRecordingChoice.bailian,
                        );
                      }
                    },
                  ),
                TextButton(
                  key: const Key('record-model-cancel'),
                  onPressed: () => Navigator.pop(context),
                  child: Text(busy ? strings.close : strings.cancel),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
