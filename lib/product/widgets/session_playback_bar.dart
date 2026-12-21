import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/app_localization.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../session_detail_controller.dart';
import 'playback_sound_sheet.dart';
import 'settings_navigation_row.dart';

class _Skip15Icon extends StatelessWidget {
  const _Skip15Icon({required this.forward});

  final bool forward;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: 28,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Transform.flip(
              flipX: forward,
              child: const Icon(Icons.replay_rounded, size: 28),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '15',
                textScaler: TextScaler.noScaling,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontSize: 9,
                  fontWeight: FontWeight.w600,
                  color: IconTheme.of(context).color,
                  height: 1,
                  letterSpacing: 0,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SessionPlaybackBar extends StatefulWidget {
  const SessionPlaybackBar({
    super.key,
    required this.controller,
    required this.showAi,
    required this.onAi,
  });

  final SessionDetailController controller;
  final bool showAi;
  final VoidCallback? onAi;

  @override
  State<SessionPlaybackBar> createState() => _SessionPlaybackBarState();
}

class _SessionPlaybackBarState extends State<SessionPlaybackBar> {
  double? _dragPositionMs;

  String _speedLabel(double speed) =>
      '${speed == speed.truncateToDouble() ? speed.toInt() : speed}×';

  Future<void> _openPlaybackSpeed() async {
    final controller = widget.controller;
    final speed = await showPreferencePicker<double>(
      context,
      title: context.strings.playbackSpeed,
      keyPrefix: 'playback-speed',
      options: SessionDetailController.playbackSpeeds,
      selected: controller.playbackSpeed,
      label: _speedLabel,
    );
    if (mounted && speed != null) await controller.setPlaybackSpeed(speed);
  }

  Future<void> _openPlaybackSound() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => PlaybackSoundSheet(controller: widget.controller),
  );

  double _labelWidth(String text, TextStyle? style) => TextPainter.computeWidth(
    text: TextSpan(text: text, style: style),
    textScaler: MediaQuery.textScalerOf(context),
    textDirection: Directionality.of(context),
    locale: Localizations.maybeLocaleOf(context),
  ).ceilToDouble();

  Widget _progress(
    int durationMs,
    bool enabled,
    double width,
    Widget back,
    Widget forward,
  ) {
    final controller = widget.controller;
    final maximum = durationMs <= 0 ? 1.0 : durationMs.toDouble();
    final value = (_dragPositionMs ?? controller.playbackPositionMs.toDouble())
        .clamp(0.0, maximum);
    String time(int ms) {
      final full = formatDuration(ms);
      return durationMs >= Duration.millisecondsPerHour
          ? full
          : full.substring(3);
    }

    final timeStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: context.productColors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    const target = ProductMetrics.touchTarget;
    const trackInset =
        target + ProductMetrics.compactGap + ProductMetrics.inlineGap;
    // On large type, let long timestamps use the space below the skip buttons.
    final total = time(durationMs);
    final timeWidth =
        2 * _labelWidth(total, timeStyle) + ProductMetrics.inlineGap;
    final inset = ((width - timeWidth) / 2).clamp(0.0, trackInset);
    return Stack(
      children: [
        Row(
          children: [
            back,
            const SizedBox(width: ProductMetrics.compactGap),
            Expanded(
              child: SizedBox(
                height: target,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 2,
                    activeTrackColor: context.productColors.primary,
                    inactiveTrackColor:
                        context.productColors.surfaceContainerHighest,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 5,
                    ),
                    // Inset the painted track while keeping both ends draggable.
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: ProductMetrics.inlineGap,
                    ),
                  ),
                  child: Slider(
                    key: const Key('product-playback-slider'),
                    value: value,
                    max: maximum,
                    semanticFormatterCallback: (v) =>
                        l10n.playbackPositionOfDuration(
                          formatDuration(v.round()),
                          formatDuration(durationMs),
                        ),
                    onChanged: enabled
                        ? (v) => setState(() => _dragPositionMs = v)
                        : null,
                    onChangeEnd: enabled
                        ? (v) {
                            setState(() => _dragPositionMs = null);
                            unawaited(controller.seekToMs(v.round()));
                          }
                        : null,
                  ),
                ),
              ),
            ),
            const SizedBox(width: ProductMetrics.compactGap),
            forward,
          ],
        ),
        Padding(
          padding: EdgeInsets.only(
            top: inset < target
                ? target
                : target / 2 + ProductMetrics.inlineGap,
            left: inset,
            right: inset,
          ),
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Text(
                      time(value.round()),
                      key: const Key('product-playback-position'),
                      style: timeStyle,
                    ),
                    Text(
                      total,
                      key: const Key('product-playback-status'),
                      style: timeStyle,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final controller = widget.controller;
    final playback = controller.playback;
    final durationMs = controller.playbackDurationMs;
    final positionMs = controller.playbackPositionMs;
    final hasAudio = controller.canPlay && durationMs > 0;
    final ready = hasAudio && !controller.playbackBusy;
    const target = ProductMetrics.touchTarget;
    final iconStyle = IconButton.styleFrom(
      fixedSize: Size.square(target),
      minimumSize: Size.square(target),
      foregroundColor: context.productColors.onSurface,
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final play = IconButton.filled(
      key: const Key('product-playback-toggle'),
      style: iconStyle.copyWith(
        fixedSize: const WidgetStatePropertyAll(
          Size.square(ProductMetrics.rowHeight),
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? null
              : context.productColors.onSurface,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? null
              : context.productColors.surface,
        ),
      ),
      tooltip: playback.isPlaying
          ? strings.pausePlayback
          : positionMs <= 0 || positionMs >= durationMs || playback.isCompleted
          ? strings.playRecordingFromStart
          : strings.resumePlayback,
      onPressed: ready ? controller.togglePlayback : null,
      icon: Icon(
        playback.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
        size: 32,
      ),
    );
    Widget skip(bool forward) => IconButton(
      key: Key(
        forward ? 'product-playback-forward15' : 'product-playback-back15',
      ),
      style: iconStyle,
      tooltip: forward ? strings.skipForward15 : strings.skipBack15,
      onPressed: ready && (forward ? positionMs < durationMs : positionMs > 0)
          ? () => controller.seekToMs(
              controller.playbackPositionMs + (forward ? 15000 : -15000),
            )
          : null,
      icon: _Skip15Icon(forward: forward),
    );
    final speedLabel = _speedLabel(controller.playbackSpeed);
    final speedStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final askStyle = Theme.of(context).textTheme.titleSmall;
    // Reserve enough space for fractional rates next to the rounded end.
    const sideMinimum = 2 * target + ProductMetrics.itemGap;
    final speedWidth = math.max(
      sideMinimum - target - ProductMetrics.inlineGap,
      _labelWidth(speedLabel, speedStyle) + ProductMetrics.inlineGap,
    );
    final settingsWidth = target + ProductMetrics.inlineGap + speedWidth;
    final options = Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          top: ProductMetrics.compactGap,
          bottom: ProductMetrics.compactGap,
          child: Ink(
            decoration: ShapeDecoration(
              color: context.productColors.surfaceContainerLow,
              shape: const StadiumBorder(),
            ),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: const Key('product-playback-sound'),
              style: iconStyle,
              tooltip: strings.playbackVolume,
              onPressed: _openPlaybackSound,
              icon: Icon(
                controller.playbackSound.volume == 0
                    ? Icons.volume_off_outlined
                    : Icons.volume_up_outlined,
                size: ProductMetrics.iconMedium,
              ),
            ),
            SizedBox(
              width: ProductMetrics.inlineGap,
              height: ProductMetrics.iconSmall,
              child: VerticalDivider(
                thickness: 1,
                color: context.productColors.outlineVariant,
              ),
            ),
            Expanded(
              child: TextButton(
                key: const Key('product-playback-speed'),
                style: TextButton.styleFrom(
                  foregroundColor: context.productColors.onSurface,
                  textStyle: speedStyle,
                  minimumSize: const Size(target, target),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: controller.playbackBusy ? null : _openPlaybackSpeed,
                child: Semantics(
                  label: '${strings.playbackSpeed}, $speedLabel',
                  excludeSemantics: true,
                  child: Text(speedLabel),
                ),
              ),
            ),
          ],
        ),
      ],
    );
    final askWidth = math.max(
      sideMinimum,
      ProductMetrics.icon +
          ProductMetrics.inlineGap +
          2 * ProductMetrics.itemGap +
          _labelWidth(strings.homeAskAi, askStyle),
    );
    Widget ask({required bool showLabel, double minWidth = sideMinimum}) =>
        widget.showAi
        ? TextButton(
            key: const Key('product-session-ai'),
            onPressed: widget.onAi,
            style: TextButton.styleFrom(
              backgroundColor: context.productColors.primaryContainer,
              foregroundColor: context.productColors.onPrimaryContainer,
              textStyle: askStyle,
              shape: const StadiumBorder(),
              minimumSize: Size(
                showLabel ? minWidth : target,
                target - 2 * ProductMetrics.compactGap,
              ),
              visualDensity: VisualDensity.standard,
              padding: EdgeInsets.symmetric(
                horizontal: showLabel ? ProductMetrics.itemGap : 0,
              ),
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            child: showLabel
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.auto_awesome_outlined,
                        size: ProductMetrics.icon,
                      ),
                      const SizedBox(width: ProductMetrics.inlineGap),
                      Text(strings.homeAskAi),
                    ],
                  )
                : Tooltip(
                    message: strings.homeAskAi,
                    child: const Icon(Icons.auto_awesome_outlined),
                  ),
          )
        : const SizedBox.shrink();
    return Material(
      color: context.productColors.surface,
      shape: Border(
        top: BorderSide(color: context.productColors.outlineVariant),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: ProductMetrics.inlineGap),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            ProductMetrics.gutter,
            ProductMetrics.itemGap,
            ProductMetrics.gutter,
            0,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (controller.playbackError != null)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        strings.playbackFailedOriginalContentIsUnchanged,
                        style: TextStyle(color: context.productColors.error),
                      ),
                    ),
                    IconButton(
                      onPressed: controller.clearPlaybackError,
                      tooltip: strings.dismissPlaybackError,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              if (!hasAudio)
                Row(
                  children: [
                    Expanded(child: Text(strings.playbackUnavailable)),
                    ask(showLabel: true),
                  ],
                )
              else
                LayoutBuilder(
                  builder: (context, constraints) {
                    final sideWidth =
                        (constraints.maxWidth - ProductMetrics.rowHeight) / 2;
                    final separateOptions = sideWidth < settingsWidth;
                    final showLabel =
                        widget.showAi &&
                        askWidth <=
                            (separateOptions
                                ? constraints.maxWidth -
                                      settingsWidth -
                                      ProductMetrics.inlineGap
                                : sideWidth);
                    final groupWidth = showLabel && !separateOptions
                        ? math.max(settingsWidth, askWidth)
                        : settingsWidth;
                    final controls = SizedBox(
                      width: groupWidth,
                      child: options,
                    );
                    final askButton = ask(
                      showLabel: showLabel,
                      minWidth: separateOptions ? sideMinimum : groupWidth,
                    );
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _progress(
                          durationMs,
                          ready,
                          constraints.maxWidth,
                          skip(false),
                          skip(true),
                        ),
                        const SizedBox(height: ProductMetrics.itemGap),
                        if (separateOptions) ...[
                          Center(child: play),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [controls, askButton],
                          ),
                        ] else
                          Row(
                            children: [
                              Expanded(
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: controls,
                                ),
                              ),
                              play,
                              Expanded(
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: askButton,
                                ),
                              ),
                            ],
                          ),
                      ],
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}
