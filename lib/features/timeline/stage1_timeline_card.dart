import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/asr/stage1_transcription_controller.dart';
import '../../core/asr/transcription_provider.dart';
import '../../core/playback/stage1_playback_controller.dart';
import '../../core/session/recording_ports.dart';
import '../../core/session/session_transfer_gateway.dart';
import '../../domain/session/session_export_result.dart';
import '../../domain/timeline/timeline_item.dart';
import '../../l10n/app_localization.dart';

/// Internal timeline diagnostics. Render typed state instead of worker logs.
class Stage1TimelineCard extends StatefulWidget {
  const Stage1TimelineCard({
    super.key,
    required this.exporter,
    required this.controller,
    this.playbackController,
    this.playbackEnabled = true,
  });

  final SessionExportPort exporter;
  final Stage1TranscriptionController controller;
  final Stage1PlaybackController? playbackController;
  final bool playbackEnabled;

  @override
  State<Stage1TimelineCard> createState() => _Stage1TimelineCardState();
}

class _Stage1TimelineCardState extends State<Stage1TimelineCard> {
  static const _pageSize = 50;
  var _visibleItemCount = _pageSize;
  String? _timelineDirectory;
  var _exporting = false;
  SessionExportResult? _export;
  SessionTransferFailure? _exportError;

  @override
  void initState() {
    super.initState();
    widget.playbackController?.addListener(_playbackChanged);
  }

  @override
  void didUpdateWidget(covariant Stage1TimelineCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playbackController != widget.playbackController) {
      oldWidget.playbackController?.removeListener(_playbackChanged);
      widget.playbackController?.addListener(_playbackChanged);
    }
  }

  @override
  void dispose() {
    widget.playbackController?.removeListener(_playbackChanged);
    super.dispose();
  }

  void _playbackChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (_timelineDirectory != controller.activeDirectory) {
      _timelineDirectory = controller.activeDirectory;
      _visibleItemCount = _pageSize;
      _export = null;
      _exportError = null;
    }
    final state = controller.workerState;
    final timeline = controller.timeline
        .where(_isVisibleTimelineItem)
        .toList(growable: false);
    final shownCount = timeline.length < _visibleItemCount
        ? timeline.length
        : _visibleItemCount;
    final playback = widget.playbackController;
    final timelineDirectory = controller.activeDirectory;
    final canOfferPlayback =
        playback != null &&
        timelineDirectory != null &&
        timelineDirectory.isNotEmpty &&
        timeline.isNotEmpty;
    final canExport =
        timelineDirectory != null &&
        timelineDirectory.isNotEmpty &&
        widget.playbackEnabled &&
        controller.activeSessionId == null &&
        !controller.recoveryCatchUpInProgress;
    return Card(
      key: const Key('stage1-transcription-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(_statusIcon(state.status)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.strings.onDeviceSpeech,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Text(_statusLabel(state.status)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _statusDescription(state.status),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                Text('ASR queue ${state.pendingChunks}/4'),
                Text(
                  'Transcribed ${_duration(state.lastTranscribedSample ~/ 16)}',
                ),
                if (controller.catchUpRequired)
                  const Text(
                    'Catch-up needed',
                    style: TextStyle(color: Color(0xFFC98B35)),
                  ),
                if (controller.recoveryCatchUpInProgress)
                  const Text(
                    'Recovery catch-up in progress',
                    style: TextStyle(color: Color(0xFFC98B35)),
                  ),
              ],
            ),
            if (controller.partial?.text.isNotEmpty == true) ...[
              const Divider(height: 24),
              Text(
                context.strings.liveTranscript,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 4),
              Text(controller.partial!.text),
            ],
            if (controller.error != null) ...[
              const SizedBox(height: 10),
              Text(
                context.strings.transcriptionUnavailable,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (controller.faultControlsAvailable) ...[
              const Divider(height: 24),
              _ResilienceConsole(controller: controller),
            ],
            if (canOfferPlayback) ...[
              const Divider(height: 24),
              _PlaybackControls(
                controller: playback,
                directory: timelineDirectory,
                enabled: widget.playbackEnabled,
              ),
            ],
            if (timelineDirectory != null && timelineDirectory.isNotEmpty) ...[
              const Divider(height: 24),
              _ExportControls(
                exporting: _exporting,
                enabled: canExport,
                result: _export,
                error: _exportError,
                onExport: () => _exportAndShare(timelineDirectory),
                onShare: _export == null
                    ? null
                    : () => _share(timelineDirectory, _export!.archivePath),
              ),
            ],
            if (timeline.isNotEmpty) ...[
              const Divider(height: 24),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.strings.liveTimeline,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  Text('$shownCount/${timeline.length}'),
                ],
              ),
              const SizedBox(height: 8),
              ...timeline
                  .take(shownCount)
                  .map(
                    (item) => _TimelineRow(
                      item: item,
                      selected:
                          playback?.snapshot.directory == timelineDirectory &&
                          playback?.selectedItemId == item.playbackId,
                      onPlay:
                          playback != null &&
                              timelineDirectory != null &&
                              widget.playbackEnabled &&
                              _isPlayableItem(item)
                          ? () => unawaited(
                              playback.playFrom(timelineDirectory, item),
                            )
                          : null,
                    ),
                  ),
              if (shownCount < timeline.length)
                Center(
                  child: OutlinedButton.icon(
                    key: const Key('timeline-load-more'),
                    onPressed: () => setState(() {
                      _visibleItemCount += _pageSize;
                    }),
                    icon: const Icon(Icons.expand_more),
                    label: Text(
                      'Show remaining items (${timeline.length - shownCount})',
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _exportAndShare(String directory) async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _export = null;
      _exportError = null;
    });
    try {
      final exported = await widget.exporter.exportSession(directory);
      if (!mounted || _timelineDirectory != directory) return;
      setState(() => _export = exported);
      await _share(directory, exported.archivePath);
    } catch (error) {
      if (mounted && _timelineDirectory == directory) {
        setState(
          () => _exportError = SessionTransferFailure.from(
            error,
            SessionTransferFailure.exportFile,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _share(String directory, String archivePath) async {
    if (_exportError != null) setState(() => _exportError = null);
    try {
      await widget.exporter.shareExport(archivePath);
    } catch (error) {
      if (mounted && _timelineDirectory == directory) {
        setState(
          () => _exportError = SessionTransferFailure.from(
            error,
            SessionTransferFailure.share,
          ),
        );
      }
    }
  }
}

class _ExportControls extends StatelessWidget {
  const _ExportControls({
    required this.exporting,
    required this.enabled,
    required this.result,
    required this.error,
    required this.onExport,
    required this.onShare,
  });

  final bool exporting;
  final bool enabled;
  final SessionExportResult? result;
  final SessionTransferFailure? error;
  final VoidCallback onExport;
  final VoidCallback? onShare;

  @override
  Widget build(BuildContext context) => Column(
    key: const Key('stage1-export-controls'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          const Icon(Icons.ios_share_outlined, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              context.strings.shareAndExport,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          if (result != null) Text(context.strings.completed),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        enabled
            ? 'Create a .momentai archive with Markdown, JSON/JSONL, WAV, original photos and an integrity manifest.'
            : 'Stop recording and wait for ASR to finish before exporting.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            key: const Key('stage1-export-session'),
            onPressed: enabled && !exporting ? onExport : null,
            icon: exporting
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.inventory_2_outlined),
            label: Text(
              exporting
                  ? context.strings.creatingAndVerifyingExport
                  : context.strings.shareMomentAI,
            ),
          ),
          if (result != null)
            OutlinedButton.icon(
              key: const Key('stage1-share-export'),
              onPressed: exporting ? null : onShare,
              icon: const Icon(Icons.share_outlined),
              label: Text(context.strings.homeShare),
            ),
        ],
      ),
      if (result != null) ...[
        const SizedBox(height: 8),
        Text(
          key: const Key('stage1-export-summary'),
          '${_duration(result!.durationMs)} · '
          '${context.strings.entries(result!.transcriptCount.toString())} · ${context.strings.photos(result!.imageCount.toString())} · '
          '${_fileSize(result!.archiveByteCount)}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 2),
        Text(
          'SHA-256 ${result!.archiveSha256}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ],
      if (error != null) ...[
        const SizedBox(height: 8),
        Text(
          error!.message,
          key: const Key('stage1-export-error'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ],
    ],
  );
}

class _ResilienceConsole extends StatelessWidget {
  const _ResilienceConsole({required this.controller});

  final Stage1TranscriptionController controller;

  @override
  Widget build(BuildContext context) {
    final enabled = controller.canInjectFault;
    final modelFaultActive = controller.modelFaultActive;
    final delayActive = controller.forcedProcessingDelayMs != 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.science_outlined, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'ASR resilience tests',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Each test affects the sherpa worker only. Use separate recordings for crash, missing model and delay tests.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              key: const Key('stage1-kill-worker'),
              onPressed: enabled && !modelFaultActive
                  ? () => _run(context, controller.injectWorkerCrashForTest)
                  : null,
              icon: const Icon(Icons.power_settings_new),
              label: const Text('Terminate worker'),
            ),
            OutlinedButton.icon(
              key: const Key('stage1-missing-model'),
              onPressed: enabled && !modelFaultActive
                  ? () => _run(context, controller.injectMissingModelForTest)
                  : null,
              icon: const Icon(Icons.folder_off_outlined),
              label: const Text('Restart without model'),
            ),
            OutlinedButton.icon(
              key: const Key('stage1-restore-model'),
              onPressed: enabled && modelFaultActive
                  ? () => _run(context, controller.restoreModelForTest)
                  : null,
              icon: const Icon(Icons.settings_backup_restore),
              label: const Text('Restore model'),
            ),
            OutlinedButton.icon(
              key: const Key('stage1-toggle-delay'),
              onPressed: enabled && !modelFaultActive
                  ? () => _run(context, controller.toggleForcedOverflowForTest)
                  : null,
              icon: Icon(delayActive ? Icons.speed : Icons.hourglass_bottom),
              label: Text(delayActive ? 'Reset speed' : 'Delay 2.5 s'),
            ),
          ],
        ),
        if (controller.faultStatus != null) ...[
          const SizedBox(height: 8),
          Text(
            controller.faultOperationInProgress
                ? 'Applying ASR test…'
                : 'Missing-model test ${modelFaultActive ? 'on' : 'off'} · delay ${controller.forcedProcessingDelayMs} ms',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        if (controller.activeSessionId == null) ...[
          const SizedBox(height: 8),
          Text(
            context.strings.startRecordingBeforeInjectingATranscriptionFault,
          ),
        ],
      ],
    );
  }

  Future<void> _run(
    BuildContext context,
    Future<void> Function() operation,
  ) async {
    try {
      await operation();
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.strings.operationFailedTryAgain)),
      );
    }
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({required this.item, required this.selected, this.onPlay});

  final TimelineItem item;
  final bool selected;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) => Semantics(
    button: onPlay != null,
    label: onPlay == null
        ? null
        : '${context.strings.playFromHere} · ${_duration(item.atMs)}',
    child: Padding(
      key: ValueKey('timeline-${item.playbackId}'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              _duration(item.atMs),
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ),
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: ValueKey('play-${item.playbackId}'),
                onTap: onPlay,
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: item.isTranscript
                        ? const Color(0xFFFFFDF8)
                        : item.isThought
                        ? const Color(0xFFF1E3BD)
                        : const Color(0xFFE9E3D7),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selected
                          ? Theme.of(context).colorScheme.primary
                          : const Color(0xFFD7D0C2),
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _TimelineContent(item: item)),
                      if (onPlay != null) ...[
                        const SizedBox(width: 8),
                        Icon(
                          selected
                              ? Icons.graphic_eq
                              : Icons.play_circle_outline,
                          size: 20,
                          color: selected
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _PlaybackControls extends StatefulWidget {
  const _PlaybackControls({
    required this.controller,
    required this.directory,
    required this.enabled,
  });

  final Stage1PlaybackController controller;
  final String directory;
  final bool enabled;

  @override
  State<_PlaybackControls> createState() => _PlaybackControlsState();
}

class _PlaybackControlsState extends State<_PlaybackControls> {
  double? dragSample;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final snapshot = controller.snapshot;
    final prepared =
        snapshot.directory == widget.directory && snapshot.isPrepared;
    final durationSamples = prepared ? snapshot.durationSamples : 0;
    final displayedSample = dragSample ?? snapshot.positionSample.toDouble();
    final positionMs = prepared
        ? (displayedSample * 1000 / snapshot.sampleRate).round()
        : 0;
    return Column(
      key: const Key('stage1-playback-controls'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.headphones_outlined, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.strings.originalAudio,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (prepared)
              Text(_playbackStateLabel(snapshot.state, context.strings)),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          widget.enabled
              ? prepared
                    ? 'Anchor ${snapshot.anchorType} · drag to seek by sample offset.'
                    : 'Tap a transcript, note, photo or bookmark to play from its saved sample offset.'
              : context.strings.playbackIsAvailableAfterRecording,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (prepared) ...[
          const SizedBox(height: 8),
          Text(
            key: const Key('playback-output-route'),
            'Output ${_playbackOutputLabel(snapshot.outputPortType, snapshot.outputPortName)}'
            ' · volume ${(snapshot.outputVolume * 100).round()}%'
            ' · gain +${snapshot.signalGainDb.toStringAsFixed(1)} dB',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              IconButton.filledTonal(
                key: const Key('playback-toggle'),
                onPressed: widget.enabled && !controller.operationInProgress
                    ? () => unawaited(controller.toggle())
                    : null,
                icon: Icon(snapshot.isPlaying ? Icons.pause : Icons.play_arrow),
                tooltip: snapshot.isPlaying
                    ? context.strings.pausePlayback
                    : context.strings.resumePlayback,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Slider(
                  key: const Key('playback-slider'),
                  min: 0,
                  max: durationSamples.toDouble(),
                  value: displayedSample.clamp(0, durationSamples.toDouble()),
                  onChangeStart:
                      widget.enabled && !controller.operationInProgress
                      ? (value) => setState(() => dragSample = value)
                      : null,
                  onChanged: widget.enabled && !controller.operationInProgress
                      ? (value) => setState(() => dragSample = value)
                      : null,
                  onChangeEnd: widget.enabled && !controller.operationInProgress
                      ? (value) {
                          setState(() => dragSample = null);
                          unawaited(controller.seek(value.round()));
                        }
                      : null,
                ),
              ),
              IconButton(
                key: const Key('playback-stop'),
                onPressed: !controller.operationInProgress
                    ? () => unawaited(controller.stop())
                    : null,
                icon: const Icon(Icons.stop),
                tooltip: context.strings.stopPlayback,
              ),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(_duration(positionMs)),
              Text(_duration(snapshot.durationMs)),
            ],
          ),
        ],
        if (controller.error != null) ...[
          const SizedBox(height: 6),
          Text(
            context.strings.playbackFailedOriginalContentIsUnchanged,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    );
  }
}

class _TimelineContent extends StatelessWidget {
  const _TimelineContent({required this.item});

  final TimelineItem item;

  @override
  Widget build(BuildContext context) {
    if (item.isTranscript) return Text(item.text);
    final imageExists =
        item.isImage &&
        item.isCommitted &&
        item.assetPath.isNotEmpty &&
        File(item.assetPath).existsSync();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (imageExists) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: Image.file(
              File(item.assetPath),
              width: 64,
              height: 64,
              cacheWidth: 192,
              cacheHeight: 192,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox.square(
                dimension: 64,
                child: Icon(Icons.broken_image_outlined),
              ),
            ),
          ),
          const SizedBox(width: 10),
        ] else if (item.isImage || item.isBookmark || item.isThought) ...[
          Icon(
            item.isBookmark
                ? Icons.bookmark
                : item.isThought
                ? Icons.edit_note_outlined
                : Icons.image_outlined,
            size: 20,
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_eventLabel(item.type, context.strings)),
              if (item.isThought && item.text.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(item.text),
              ],
              if (item.isCaptureEvent) ...[
                const SizedBox(height: 2),
                Text(
                  _captureStateLabel(item),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

bool _isVisibleTimelineItem(TimelineItem item) =>
    item.isTranscript ||
    (item.isCaptureEvent &&
        const {'image', 'bookmark', 'thought'}.contains(item.type)) ||
    const {
      'photo',
      'audio_interruption_began',
      'audio_interruption_ended',
      'user_pause_began',
      'user_pause_ended',
      'session_recovered',
      'asr_worker_crash_injected',
      'asr_worker_crashed',
      'asr_worker_restarted',
      'asr_model_missing_injected',
      'asr_model_unavailable',
      'asr_model_restored',
      'asr_queue_overflow',
      'asr_catchup_started',
      'asr_catchup_completed',
      'asr_recovery_catchup_started',
      'asr_recovery_catchup_completed',
    }.contains(item.type);

bool _isPlayableItem(TimelineItem item) =>
    item.isTranscript || !item.isCaptureEvent || item.isCommitted;

String _playbackStateLabel(String state, AppLocalizations strings) =>
    switch (state) {
      'playing' => strings.playing,
      'paused' => strings.paused,
      'completed' => strings.completed,
      'failed' => strings.failed,
      _ => strings.tapToListen,
    };

String _playbackOutputLabel(String portType, String portName) {
  final normalized = portType.toLowerCase();
  if (normalized.contains('speaker')) return 'Speaker';
  if (normalized.contains('receiver')) return 'Receiver';
  if (normalized.contains('headphone') || normalized.contains('headset')) {
    return 'Headphones${portName.isEmpty ? '' : ' ($portName)'}';
  }
  if (normalized.contains('bluetooth')) {
    return 'Bluetooth${portName.isEmpty ? '' : ' ($portName)'}';
  }
  if (normalized.contains('airplay')) {
    return 'AirPlay${portName.isEmpty ? '' : ' ($portName)'}';
  }
  return portName.isNotEmpty
      ? portName
      : (portType.isNotEmpty ? portType : 'Detecting');
}

String _statusLabel(TranscriptionWorkerStatus status) => switch (status) {
  TranscriptionWorkerStatus.uninitialized => 'Idle',
  TranscriptionWorkerStatus.loadingModel => 'Loading',
  TranscriptionWorkerStatus.ready => 'Ready',
  TranscriptionWorkerStatus.transcribing => 'Transcribing',
  TranscriptionWorkerStatus.catchUpRequired => 'Catch-up',
  TranscriptionWorkerStatus.failed => 'Failed',
  TranscriptionWorkerStatus.disposed => 'Closed',
};

String _statusDescription(TranscriptionWorkerStatus status) => switch (status) {
  TranscriptionWorkerStatus.uninitialized => 'Starting the ASR worker.',
  TranscriptionWorkerStatus.loadingModel => 'Loading the local speech model.',
  TranscriptionWorkerStatus.ready =>
    'Local model ready. Audio capture runs independently.',
  TranscriptionWorkerStatus.transcribing =>
    'Processing committed chunks without blocking capture.',
  TranscriptionWorkerStatus.catchUpRequired =>
    'ASR queue gap detected. Catch-up runs after recording.',
  TranscriptionWorkerStatus.failed =>
    'Local transcription unavailable. Audio capture is independent.',
  TranscriptionWorkerStatus.disposed => 'ASR worker released.',
};

IconData _statusIcon(TranscriptionWorkerStatus status) => switch (status) {
  TranscriptionWorkerStatus.ready ||
  TranscriptionWorkerStatus.transcribing => Icons.subtitles_outlined,
  TranscriptionWorkerStatus.failed => Icons.error_outline,
  TranscriptionWorkerStatus.catchUpRequired => Icons.pending_actions_outlined,
  _ => Icons.downloading_outlined,
};

String _eventLabel(String type, AppLocalizations strings) => switch (type) {
  'photo' => strings.photo,
  'image' => 'Image anchor',
  'bookmark' => strings.highlight,
  'thought' => strings.textNote,
  'audio_interruption_began' => strings.systemAudioInterrupted,
  'audio_interruption_ended' => strings.systemAudioRestored,
  'user_pause_began' => strings.recordingPaused,
  'user_pause_ended' => 'Recording resumed or stopped',
  'session_recovered' => strings.unfinishedRecordingSafelyRecovered,
  'asr_worker_crash_injected' => 'ASR termination injected',
  'asr_worker_crashed' => 'ASR worker exited',
  'asr_worker_restarted' => 'ASR worker restarted',
  'asr_model_missing_injected' => 'Missing model injected',
  'asr_model_unavailable' => 'Model initialization failed',
  'asr_model_restored' => 'Model restored',
  'asr_queue_overflow' => 'ASR queue full',
  'asr_catchup_started' => 'ASR catch-up started',
  'asr_catchup_completed' => 'ASR catch-up complete',
  'asr_recovery_catchup_started' => 'Recovery catch-up started',
  'asr_recovery_catchup_completed' => 'Recovery catch-up complete',
  _ => type,
};

String _captureStateLabel(TimelineItem item) => switch (item.captureState) {
  'committed' =>
    item.isImage
        ? 'Image and anchor committed together'
        : item.isThought
        ? 'Text and anchor committed together'
        : 'Anchor committed',
  'pending' => 'Saving',
  'failed' =>
    'Commit failed · ${item.assetState.isEmpty ? 'no valid asset' : item.assetState}',
  'tombstoned' => 'Deleted',
  _ => item.captureState,
};

String _duration(int milliseconds) {
  final value = Duration(milliseconds: milliseconds);
  final hours = value.inHours.toString().padLeft(2, '0');
  final minutes = (value.inMinutes % 60).toString().padLeft(2, '0');
  final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
  return '$hours:$minutes:$seconds';
}

String _fileSize(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  return '$bytes B';
}
