// ignore_for_file: prefer_initializing_formals
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../domain/timeline/timeline_item.dart';
import '../local_search.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import 'missing_original_photo.dart';
import 'search_highlighted_text.dart';

class ProductTimelineRow extends StatelessWidget {
  const ProductTimelineRow({
    super.key,
    required this.item,
    required this.isFirst,
    required this.isLast,
    this.selected = false,
    this.playing = false,
    this.canPlay = false,
    this.onPlay,
    this.onOpenImage,
    this.gapControls,
    this.repairingGap = false,
    String? inactivePlaybackLabel = '',
    this.showImagePlaybackAction = true,
    this.displayText,
    this.searchQuery = '',
    this.activeSearchRange,
    this.citationRange,
    this.speakerLabel,
    this.transcriptTextKey,
  }) : _inactivePlaybackLabel = inactivePlaybackLabel;

  final TimelineItem item;
  final bool isFirst;
  final bool isLast;
  final bool selected;
  final bool playing;
  final bool canPlay;
  final VoidCallback? onPlay;
  final VoidCallback? onOpenImage;
  final Widget? gapControls;
  final bool repairingGap;
  final String? _inactivePlaybackLabel;
  String? get inactivePlaybackLabel => _inactivePlaybackLabel == ''
      ? l10n.playbackUnavailable
      : _inactivePlaybackLabel;
  final bool showImagePlaybackAction;
  final String? displayText;
  final String searchQuery;
  final SearchTextRange? activeSearchRange;
  final SearchTextRange? citationRange;
  final String? speakerLabel;
  final Key? transcriptTextKey;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final committedAnchor = !item.isCaptureEvent || item.isCommitted;
    final playable =
        committedAnchor &&
        (item.isTranscript || item.isThought || item.isBookmark);
    final (icon, label, color) = repairingGap
        ? (
            Icons.subtitles_outlined,
            l10n.gapTranscribing,
            context.productColors.primary,
          )
        : _visuals(context, item);
    final hideLabel =
        item.isTranscript &&
        item.type != 'liveDraft' &&
        !repairingGap &&
        citationRange == null &&
        label == l10n.transcript;
    final time = formatDuration(item.atMs);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            key: ValueKey('timeline-rail-${item.playbackId}'),
            width: 24,
            child: Stack(
              alignment: Alignment.topCenter,
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _TimelineRailPainter(
                      isFirst: isFirst,
                      isLast: isLast,
                      color: selected
                          ? context.productColors.primary
                          : context.productColors.outlineVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: selected
                          ? context.productColors.primary
                          : context.productColors.surface,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: selected ? context.productColors.primary : color,
                        width: selected ? 2 : 1.5,
                      ),
                    ),
                    child: Icon(
                      selected && playing ? Icons.graphic_eq_rounded : icon,
                      semanticLabel: hideLabel ? label : null,
                      size: 13,
                      color: selected ? context.productColors.onPrimary : color,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Material(
                key: ValueKey('product-timeline-${item.playbackId}'),
                color: item.isBookmark
                    ? context.productColors.tertiaryContainer
                    : selected
                    ? context.productColors.primaryContainer
                    : item.isThought
                    ? context.productColors.surfaceContainerLow
                    : context.productColors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    ProductMetrics.controlRadius,
                  ),
                  side: BorderSide(
                    color: selected || citationRange != null
                        ? context.productColors.primary
                        : activeSearchRange != null
                        ? context.productColors.tertiary
                        : Colors.transparent,
                    width: selected || activeSearchRange != null ? 1.5 : 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: playable && canPlay ? onPlay : null,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 56),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Semantics(
                                label: l10n.recordingTime((time).toString()),
                                child: ExcludeSemantics(
                                  child: Text(
                                    time,
                                    key: ValueKey(
                                      'timeline-time-${item.playbackId}',
                                    ),
                                    maxLines: 1,
                                    style: TextStyle(
                                      color: context
                                          .productColors
                                          .onSurfaceVariant,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w400,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (hideLabel)
                                const Spacer()
                              else
                                Expanded(
                                  child: Text(
                                    citationRange == null
                                        ? label
                                        : l10n.citedPassage,
                                    maxLines: 1,
                                    textAlign: TextAlign.right,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: color,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              if (playable && canPlay) ...[
                                const SizedBox(width: 4),
                                Icon(
                                  selected && playing
                                      ? Icons.graphic_eq_rounded
                                      : Icons.play_arrow_rounded,
                                  color: selected
                                      ? context.productColors.secondary
                                      : context.productColors.onSurfaceVariant,
                                  size: 16,
                                  semanticLabel: selected && playing
                                      ? l10n.playing867
                                      : l10n.tapToListen,
                                ),
                              ],
                            ],
                          ),
                          if (item.isTranscript) ...[
                            if (speakerLabel != null) ...[
                              const SizedBox(height: 8),
                              _SpeakerBadge(label: speakerLabel!),
                            ],
                            const SizedBox(height: 8),
                            KeyedSubtree(
                              key: transcriptTextKey,
                              child: SearchHighlightedText(
                                (displayText ?? item.text).isEmpty
                                    ? l10n.noText
                                    : displayText ?? item.text,
                                query: searchQuery,
                                activeRange: activeSearchRange,
                                citationRange: citationRange,
                                style: context.productReadingBody,
                              ),
                            ),
                          ] else if (item.isThought) ...[
                            const SizedBox(height: 8),
                            SearchHighlightedText(
                              _thoughtText(item),
                              query: searchQuery,
                              activeRange: activeSearchRange,
                              style: context.productReadingBody,
                            ),
                          ] else if (item.isImage) ...[
                            const SizedBox(height: 10),
                            _ImagePreview(
                              path: item.assetPath,
                              onTap: onOpenImage,
                            ),
                            if (item.wallTime.isNotEmpty ||
                                showImagePlaybackAction) ...[
                              const SizedBox(height: 8),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (item.wallTime.isNotEmpty)
                                    Text(
                                      _wallTimeLabel(item.wallTime),
                                      style: TextStyle(
                                        color: context
                                            .productColors
                                            .onSurfaceVariant,
                                        fontSize: 12,
                                      ),
                                    ),
                                  if (showImagePlaybackAction)
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton.icon(
                                        key: ValueKey(
                                          'play-image-${item.playbackId}',
                                        ),
                                        onPressed: item.isCommitted && canPlay
                                            ? onPlay
                                            : null,
                                        icon: const Icon(
                                          Icons.play_arrow_rounded,
                                        ),
                                        label: Text(l10n.playFromHere),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ] else if (!item.isBookmark) ...[
                            const SizedBox(height: 6),
                            Text(
                              repairingGap
                                  ? transcriptionGapLabel(
                                      item.sampleOffset,
                                      _number(item.payload['toSample']),
                                      rangeOnly: true,
                                    )
                                  : _systemEventLabel(item),
                              style: TextStyle(
                                color: context.productColors.onSurfaceVariant,
                              ),
                            ),
                          ],
                          ?gapControls,
                          if (item.isCaptureEvent && !item.isCommitted) ...[
                            const SizedBox(height: 10),
                            Text(
                              l10n.thisEventWasNotSavedSuccessfullyAnd,
                              style: TextStyle(
                                color: context.productColors.error,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                          if (playable &&
                              !canPlay &&
                              inactivePlaybackLabel != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              inactivePlaybackLabel!,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color:
                                        context.productColors.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static (IconData, String, Color) _visuals(
    BuildContext context,
    TimelineItem item,
  ) {
    if (item.type == 'gapTranscript') {
      return (
        Icons.notes_rounded,
        l10n.gapTranscriptSource,
        context.productColors.onSurfaceVariant,
      );
    }
    if (item.type == 'bailian_transcription_gap') {
      return (
        Icons.subtitles_off_outlined,
        l10n.homeRealtimeTextGap,
        context.productColors.tertiary,
      );
    }
    if (item.isTranscript) {
      return (
        Icons.notes_rounded,
        item.type == 'liveDraft' ? l10n.captureLiveDraft : l10n.transcript,
        context.productColors.onSurfaceVariant,
      );
    }
    if (item.isImage) {
      return (
        Icons.photo_outlined,
        l10n.photos869,
        context.productColors.onSurfaceVariant,
      );
    }
    if (item.isThought) {
      return (
        Icons.edit_note_rounded,
        l10n.note,
        context.productColors.onSurfaceVariant,
      );
    }
    if (item.isBookmark) {
      return (
        Icons.outlined_flag_rounded,
        l10n.highlight,
        context.productColors.tertiary,
      );
    }
    if (item.type == 'user_pause_began') {
      return (
        Icons.pause_rounded,
        l10n.pauseRecording,
        context.productColors.onSurfaceVariant,
      );
    }
    if (item.type == 'user_pause_ended') {
      return (
        Icons.mic_rounded,
        l10n.resumeRecording,
        context.productColors.onSurfaceVariant,
      );
    }
    return (
      Icons.info_outline_rounded,
      l10n.recordingEvent,
      context.productColors.onSurfaceVariant,
    );
  }

  static String _thoughtText(TimelineItem item) => item.text.isNotEmpty
      ? item.text
      : item.payload['text']?.toString() ?? l10n.emptyNote;

  static String _wallTimeLabel(String raw) {
    final date = DateTime.tryParse(raw)?.toLocal();
    if (date == null) return '';
    String two(int value) => value.toString().padLeft(2, '0');
    return l10n.takenAt(
      (two(date.hour)).toString(),
      (two(date.minute)).toString(),
      (two(date.second)).toString(),
    );
  }

  static String _systemEventLabel(TimelineItem item) => switch (item.type) {
    'bailian_transcription_gap' => transcriptionGapLabel(
      item.sampleOffset,
      _number(item.payload['toSample']),
    ),
    'session_started' => l10n.recordingStarted,
    'session_stopped' => l10n.recordingSafelyFinished,
    'session_recovered' => l10n.unfinishedRecordingSafelyRecovered,
    'user_pause_began' => l10n.microphoneStoppedAudioPositionIsUnchanged,
    'user_pause_ended' => _pauseEndedLabel(item),
    'audio_interruption_began' => l10n.systemAudioInterrupted,
    'audio_interruption_ended' ||
    'audio_interruption_restarted' => l10n.systemAudioRestored,
    'stage1_s1_5_application_background' =>
      l10n.appMovedToBackgroundRecordingContinues,
    'stage1_s1_5_application_foreground' => l10n.appReturnedToForeground,
    'stage1_s1_5_protected_data_unavailable' =>
      l10n.deviceLockedRecordingContinues,
    'stage1_s1_5_protected_data_available' => l10n.deviceDataAvailableAgain,
    'audio_route_changed' => l10n.audioDeviceChanged,
    'stage0_asr_probe_stop_snapshot' => l10n.localTranscriptionIsFinishing,
    _ => l10n.systemEventRecorded,
  };

  static String _pauseEndedLabel(TimelineItem item) {
    final duration = _number(item.payload['duration_ms']);
    final reason = item.payload['end_reason']?.toString();
    if (reason == 'resumed' && duration >= 1000) {
      return l10n.pauseDurationLabel(formatDuration(duration));
    }
    final prefix = switch (reason) {
      'session_stopped' => l10n.safelyFinishedWhilePaused,
      'session_recovered' => l10n.safelyFinishedAfterRecoveringAPausedRecording,
      _ => l10n.recordingResumedFromTheSameAudioPosition889,
    };
    return duration > 0
        ? l10n.pausedFor(
            (prefix).toString(),
            (formatDuration(duration)).toString(),
          )
        : prefix;
  }
}

class _SpeakerBadge extends StatelessWidget {
  const _SpeakerBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: context.productColors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      label,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: context.productColors.onSurfaceVariant,
      ),
    ),
  );
}

int _number(Object? value) =>
    value is num ? value.round() : int.tryParse('$value') ?? 0;

class _TimelineRailPainter extends CustomPainter {
  const _TimelineRailPainter({
    required this.isFirst,
    required this.isLast,
    required this.color,
  });

  final bool isFirst;
  final bool isLast;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const nodeCenterY = 22.0;
    final x = size.width / 2;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(x, isFirst ? nodeCenterY : 0),
      Offset(x, isLast ? nodeCenterY : size.height),
      paint,
    );
  }

  @override
  bool shouldRepaint(_TimelineRailPainter oldDelegate) =>
      oldDelegate.isFirst != isFirst ||
      oldDelegate.isLast != isLast ||
      oldDelegate.color != color;
}

class _ImagePreview extends StatelessWidget {
  const _ImagePreview({required this.path, required this.onTap});

  final String path;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return InkWell(
      key: ValueKey('open-image-$path'),
      onTap: path.isEmpty ? null : onTap,
      borderRadius: BorderRadius.circular(14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: AspectRatio(
          aspectRatio: 4 / 3,
          child: path.isEmpty
              ? const MissingOriginalPhoto()
              : Image.file(
                  File(path),
                  fit: BoxFit.cover,
                  cacheWidth: 900,
                  semanticLabel: l10n.openOriginalPhoto,
                  errorBuilder: (_, _, _) => const MissingOriginalPhoto(),
                ),
        ),
      ),
    );
  }
}
