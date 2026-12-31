import 'dart:async';

import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/asr/bailian_recording.dart';
import '../../domain/session/capture_snapshot.dart';
import '../app_coordinator.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../timeline_display_item.dart';
import '../widgets/product_timeline_card.dart';

class ProductCapturePage extends StatefulWidget {
  const ProductCapturePage({
    super.key,
    required this.coordinator,
    this.onOpenDetails,
  });

  final AppCoordinator coordinator;
  final Future<void> Function(String sessionId)? onOpenDetails;

  @override
  State<ProductCapturePage> createState() => _ProductCapturePageState();
}

class _ProductCapturePageState extends State<ProductCapturePage> {
  static const _timelineTailThreshold = 24.0;

  Timer? _timelineTimer;
  final _captureScrollController = ScrollController();
  var _allowPop = false;
  var _followTimelineTail = true;
  var _userDraggingTimeline = false;
  var _followRequest = 0;
  var _lastBookmarkTap = 0;
  (int, String, String)? _lastTail;
  String? _detailNavigationSessionId;
  Object? _detailNavigationError;

  AppCoordinator get coordinator => widget.coordinator;

  @override
  void initState() {
    super.initState();
    unawaited(coordinator.refreshCaptureTimeline());
    _timelineTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted && coordinator.hasActiveCapture) {
        unawaited(coordinator.refreshCaptureTimeline());
      }
    });
  }

  @override
  void dispose() {
    _timelineTimer?.cancel();
    _captureScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return AnimatedBuilder(
      animation: coordinator,
      builder: (context, _) {
        final snapshot = coordinator.capture;
        final terminal =
            snapshot.state == 'completed' ||
            snapshot.state == 'completed_with_gaps';
        if (terminal && !coordinator.isBusy && _detailNavigationError == null) {
          _scheduleOpenDetails(snapshot.sessionId);
        }
        return PopScope<void>(
          canPop: _allowPop || !coordinator.hasActiveCapture,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_confirmLeaveCapture());
          },
          child: Scaffold(
            appBar: AppBar(
              toolbarHeight: terminal
                  ? null
                  : MediaQuery.textScalerOf(context).scale(1) > 1.4
                  ? 88
                  : 64,
              title: terminal
                  ? Text(l10n.openingRecording)
                  : _CaptureAppBarTitle(snapshot: snapshot),
            ),
            body: SafeArea(
              top: false,
              child: terminal
                  ? _CaptureDirectingView(
                      hasGaps: snapshot.state == 'completed_with_gaps',
                      error: _detailNavigationError,
                      onRetry: () => _retryOpenDetails(snapshot.sessionId),
                    )
                  : _activeCaptureBody(context),
            ),
            bottomNavigationBar: terminal
                ? null
                : _CaptureDock(
                    coordinator: coordinator,
                    onCamera: _openCamera,
                    onThought: _openThought,
                    onBookmark: _addBookmark,
                    pauseButton: _pauseButton(),
                    endButton: _endButton(),
                  ),
          ),
        );
      },
    );
  }

  Widget _activeCaptureBody(BuildContext context) {
    final snapshot = coordinator.capture;
    final interrupted = snapshot.state == 'interrupted';
    final paused = snapshot.state == 'paused';
    final saved = coordinator.captureTimeline;
    final cloud = snapshot.bailianRealtime ? coordinator.bailian : null;
    final timeline = readingTimeline(
      cloud?.liveTimeline(snapshot.sessionId, saved) ?? saved,
      (row) => row,
    );
    final readError = coordinator.timelineError != null && timeline.isNotEmpty;
    final hasHeader =
        cloud == null || paused || interrupted || timeline.isEmpty;
    _scheduleTimelineTailFollow(
      timeline.length,
      timeline.lastOrNull?.text ?? '',
      cloud?.partial ?? '',
    );

    final content = Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _handleCaptureScroll,
          child: ListView.builder(
            key: const Key('product-capture-page'),
            controller: _captureScrollController,
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
            itemCount:
                (hasHeader ? 1 : 0) + timeline.length + (readError ? 1 : 0),
            itemBuilder: (context, index) {
              if (!hasHeader || index > 0) {
                final rowIndex = hasHeader ? index - 1 : index;
                if (rowIndex == timeline.length) {
                  return _TimelineReadError(
                    onRetry: coordinator.refreshCaptureTimeline,
                  );
                }
                final item = timeline[rowIndex];
                return ProductTimelineRow(
                  item: item,
                  isFirst: rowIndex == 0,
                  isLast: rowIndex == timeline.length - 1,
                  inactivePlaybackLabel: null,
                  showImagePlaybackAction: false,
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (interrupted || paused)
                    Padding(
                      padding: const EdgeInsets.only(
                        bottom: ProductMetrics.inlineGap,
                      ),
                      child: Text(
                        interrupted
                            ? (snapshot.canResumeAfterInterruption
                                  ? l10n.recordingWasInterruptedCheckMicrophoneAccessAnd
                                  : l10n.recordingIsInterruptedWaitingForTheSystem)
                            : l10n.youCanStillAddPhotosNotesAnd,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: interrupted
                              ? context.productColors.tertiary
                              : context.productColors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (cloud == null)
                    _RecordingStatusPanel(coordinator: coordinator),
                  if (timeline.isEmpty) _LiveTimeline(coordinator: coordinator),
                ],
              );
            },
          ),
        ),
        if (timeline.isNotEmpty && !_followTimelineTail)
          Positioned(
            right: 20,
            bottom: 14,
            child: FilledButton.tonalIcon(
              key: const Key('capture-jump-to-latest'),
              onPressed: _resumeTimelineTailFollow,
              icon: const Icon(Icons.arrow_downward_rounded),
              label: Text(l10n.jumpToLatest),
            ),
          ),
      ],
    );
    if (cloud == null) return content;
    return Column(
      children: [
        _RecordingStatusPanel(coordinator: coordinator),
        Expanded(child: content),
      ],
    );
  }

  bool _handleCaptureScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _userDraggingTimeline = true;
    } else if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      _setTimelineTailFollow(
        notification.metrics.extentAfter <= _timelineTailThreshold,
      );
    } else if (notification is ScrollEndNotification && _userDraggingTimeline) {
      _userDraggingTimeline = false;
      _setTimelineTailFollow(
        notification.metrics.extentAfter <= _timelineTailThreshold,
      );
    }
    return false;
  }

  void _setTimelineTailFollow(bool value) {
    if (_followTimelineTail == value || !mounted) return;
    setState(() => _followTimelineTail = value);
  }

  void _scheduleTimelineTailFollow(
    int itemCount,
    String lastText,
    String draft,
  ) {
    // A final can replace a shorter preview without adding another row.
    final tail = (itemCount, lastText, draft);
    if (_lastTail == tail) return;
    _lastTail = tail;
    if (!_followTimelineTail) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _followTimelineTail) {
        unawaited(_scrollToTimelineTail());
      }
    });
  }

  void _resumeTimelineTailFollow() {
    _setTimelineTailFollow(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_scrollToTimelineTail());
    });
  }

  Future<void> _scrollToTimelineTail() async {
    if (_userDraggingTimeline || !_captureScrollController.hasClients) return;
    final request = ++_followRequest;
    final position = _captureScrollController.position;
    final target = position.maxScrollExtent;
    if ((target - position.pixels).abs() <= 1) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _captureScrollController.jumpTo(target);
    } else {
      await _captureScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    // A long lazily built list estimates its extent from the first screen.
    // Re-check after layout, but never pull a reader back from an older row.
    for (var i = 0; i < 3; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          request != _followRequest ||
          !_followTimelineTail ||
          _userDraggingTimeline ||
          !_captureScrollController.hasClients ||
          position != _captureScrollController.position ||
          position.extentAfter <= 1) {
        return;
      }
      _captureScrollController.jumpTo(position.maxScrollExtent);
    }
  }

  Widget _endButton() {
    final snapshot = coordinator.capture;
    final busy = coordinator.isBusy || snapshot.state == 'finalizing';
    final colors = context.productColors;
    final label = busy ? l10n.finishingSafely464 : l10n.captureEndLabel;
    final compact = _compactCaptureLabels(context);
    return FilledButton.icon(
      key: const Key('end-product-recording'),
      style: FilledButton.styleFrom(
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
        shape: const StadiumBorder(),
        minimumSize: const Size(0, ProductMetrics.rowHeight),
        padding: const EdgeInsets.symmetric(horizontal: ProductMetrics.itemGap),
      ),
      onPressed: snapshot.canStop && !busy && !coordinator.isCaptureActionBusy
          ? _confirmStop
          : null,
      icon: busy
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.stop_rounded),
      label: Text(
        compact
            ? (busy ? l10n.captureSavingShort : l10n.captureEndShort)
            : label,
        semanticsLabel: label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _pauseButton() {
    final snapshot = coordinator.capture;
    final waiting = snapshot.state == 'interrupted' && !snapshot.canResume;
    final label = waiting
        ? l10n.waitingToResume
        : snapshot.canResume
        ? l10n.resumeRecording
        : l10n.pauseRecording;
    final busy = coordinator.isCaptureActionBusy || coordinator.isBusy;
    final shortLabel = waiting
        ? label
        : snapshot.canResume
        ? l10n.captureResumeLabel
        : l10n.capturePauseLabel;
    return Tooltip(
      key: const Key('toggle-product-recording-pause'),
      message: label,
      excludeFromSemantics: true,
      child: FilledButton.tonalIcon(
        style: FilledButton.styleFrom(
          backgroundColor: context.productColors.surfaceContainer,
          foregroundColor: context.productColors.onSurface,
          minimumSize: const Size(0, ProductMetrics.rowHeight),
          padding: const EdgeInsets.symmetric(
            horizontal: ProductMetrics.inlineGap,
          ),
          shape: const StadiumBorder(),
        ),
        onPressed: !busy && (snapshot.canPause || snapshot.canResume)
            ? _togglePause
            : null,
        icon: Icon(
          waiting
              ? Icons.hourglass_empty_rounded
              : snapshot.canResume
              ? Icons.play_arrow_rounded
              : Icons.pause_rounded,
        ),
        label: Text(shortLabel, semanticsLabel: label),
      ),
    );
  }

  Future<void> _togglePause() async {
    final wasPaused = coordinator.capture.canResume;
    try {
      if (wasPaused) {
        await coordinator.resumeRecording();
      } else {
        await coordinator.pauseRecording();
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            wasPaused
                ? l10n.cannotResumeRecordingRightNowCheckMicrophone
                : l10n.pausingDidNotFinishSafelyCheckThe,
          ),
        ),
      );
    }
  }

  Future<void> _confirmLeaveCapture() async {
    if (!coordinator.hasActiveCapture) {
      _leavePage();
      return;
    }
    if (coordinator.capture.state == 'finalizing') {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.savingTheFinalAudioSegmentYouCan)),
      );
      return;
    }
    if (!coordinator.needsBackgroundExitConfirmation) {
      _leavePage();
      return;
    }
    final paused = coordinator.capture.state == 'paused';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          paused
              ? l10n.returnHomeAndStayPaused
              : l10n.returnHomeAndKeepRecording,
        ),
        content: Text(
          paused
              ? l10n.theMicrophoneWillRemainStoppedReturnTo
              : l10n.recordingWillContinueHomeWillShowThe,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.stayHere),
          ),
          FilledButton(
            key: const Key('confirm-background-recording'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.returnHome),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      coordinator.acknowledgeBackgroundExit();
      _leavePage();
    }
  }

  void _leavePage() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  void _scheduleOpenDetails(String sessionId) {
    if (sessionId.isEmpty || _detailNavigationSessionId == sessionId) return;
    _detailNavigationSessionId = sessionId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_openDetails(sessionId));
    });
  }

  Future<void> _openDetails(String sessionId) async {
    final openDetails = widget.onOpenDetails;
    if (openDetails == null) {
      _leavePage();
      return;
    }
    try {
      await openDetails(sessionId);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _detailNavigationError = error;
        _detailNavigationSessionId = null;
      });
    }
  }

  void _retryOpenDetails(String sessionId) {
    setState(() => _detailNavigationError = null);
    _scheduleOpenDetails(sessionId);
  }

  bool _sameRecording(CaptureSnapshot original) =>
      coordinator.capture.sessionId == original.sessionId &&
      coordinator.capture.directory == original.directory &&
      const {'recording', 'paused'}.contains(coordinator.capture.state);

  Future<void> _openCamera() async {
    final original = coordinator.capture;
    final paused = original.state == 'paused';
    if (!coordinator.cameraPurposeExplained) {
      final allowed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            paused
                ? l10n.takePhotosWhilePaused
                : l10n.recordingContinuesWhileTakingPhotos,
          ),
          content: Text(
            paused
                ? l10n.momentaiUsesTheCameraOnlyWhenYou
                : l10n.momentaiUsesTheCameraOnlyWhenYou483,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.notNow484),
            ),
            FilledButton(
              key: const Key('confirm-open-product-camera'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.openCamera),
            ),
          ],
        ),
      );
      if (allowed != true || !mounted || !_sameRecording(original)) return;
      coordinator.markCameraPurposeExplained();
    }
    try {
      final result = await coordinator.openCamera();
      if (!mounted ||
          !_sameRecording(original) ||
          result['cancelled'] == true) {
        return;
      }
      final count = _number(result['photoCount']);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            paused
                ? l10n.safelySavedPhotosRecordingRemainsPaused(
                    (count).toString(),
                  )
                : l10n.safelySavedPhotosRecordingContinuedThroughout(
                    (count).toString(),
                  ),
          ),
        ),
      );
    } catch (_) {
      if (!mounted || !_sameRecording(original)) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.cameraUnavailable),
          content: Text(
            paused
                ? l10n.recordingIsStillPausedAndSavedContent
                : l10n.recordingContinuesAndSavedContentIsUnaffected,
          ),
          actions: [
            TextButton(
              key: const Key('open-settings-for-product-camera'),
              onPressed: () async {
                Navigator.pop(context);
                try {
                  await coordinator.openSystemSettings();
                } catch (_) {
                  // The recording remains active; settings can be opened later.
                }
              },
              child: Text(l10n.systemSettings),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: Text(paused ? l10n.keepPaused : l10n.resumeRecording),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _openThought() async {
    final now = coordinator.capture;
    final anchor = (sessionId: now.sessionId, sample: now.committedSamples);
    final result = await showDialog<Map<Object?, Object?>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ThoughtDialog(coordinator: coordinator, anchor: anchor),
    );
    if (result == null ||
        !mounted ||
        !_sameRecording(now) ||
        _followTimelineTail) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.noteSavedBrief)));
  }

  Future<void> _addBookmark() async {
    if (!coordinator.canStartCaptureAction(CaptureAction.bookmark)) return;
    final original = coordinator.capture;
    final tap = ++_lastBookmarkTap;
    try {
      final result = await coordinator.addBookmark();
      if (!mounted || !_sameRecording(original) || tap != _lastBookmarkTap) {
        return;
      }
      final saved = coordinator.captureTimeline
          .where((item) => item.isBookmark && item.isCommitted)
          .toList();
      final index = saved.indexWhere(
        (item) => item.eventId == result['eventId'],
      );
      final message = index < 0 || coordinator.timelineError != null
          ? l10n.highlightSavedAtThisMoment
          : l10n.highlightSavedAt(
              '${index + 1}',
              formatDuration(saved[index].atMs),
            );
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (!mounted || !_sameRecording(original)) return;
      ScaffoldMessenger.of(context).removeCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            coordinator.capture.state == 'paused'
                ? l10n.highlightWasNotSavedRecordingRemainsPaused
                : l10n.highlightWasNotSavedRecordingContinuesTry,
          ),
        ),
      );
    }
  }

  Future<void> _confirmStop() async {
    final paused = coordinator.capture.state == 'paused';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.finishThisRecording),
        content: Text(
          paused
              ? l10n.audioIsPausedMomentAIWillSaveThe
              : l10n.momentaiWillSaveTheFinalAudioSegment,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('confirm-end-product-recording'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.finishAndSave),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await coordinator.stopRecording();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.finishingHasNotCompletedSafelyTryAgain)),
      );
    }
  }
}

class _CaptureAppBarTitle extends StatelessWidget {
  const _CaptureAppBarTitle({required this.snapshot});

  final CaptureSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final interrupted = snapshot.state == 'interrupted';
    final paused = snapshot.state == 'paused';
    final finalizing = snapshot.state == 'finalizing';
    final transitioningPause = const {
      'pausing',
      'resuming',
    }.contains(snapshot.state);
    return Row(
      children: [
        Expanded(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                interrupted
                    ? Icons.pause_circle_filled_rounded
                    : paused || transitioningPause
                    ? Icons.pause_circle_outline_rounded
                    : Icons.fiber_manual_record,
                size: 13,
                color: interrupted || transitioningPause
                    ? context.productColors.tertiary
                    : paused
                    ? context.productColors.primary
                    : context.productColors.error,
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  finalizing
                      ? l10n.finishingSafely464
                      : interrupted
                      ? l10n.recordingInterrupted
                      : snapshot.state == 'pausing'
                      ? l10n.pausingSafely
                      : snapshot.state == 'resuming'
                      ? l10n.resumingRecording
                      : paused
                      ? l10n.recordingPaused
                      : l10n.recording506,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              formatDuration(snapshot.capturedMs),
              key: const Key('product-capture-duration'),
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            ExcludeSemantics(
              child: SizedBox(
                key: const Key('capture-state-wave'),
                height: 9,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final height in const [
                      3.0,
                      6.0,
                      9.0,
                      5.0,
                      7.0,
                      4.0,
                      2.0,
                    ])
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 1),
                        width: 2,
                        height: snapshot.state == 'recording' ? height : 2,
                        decoration: BoxDecoration(
                          color: context.productColors.primary,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

bool _compactCaptureLabels(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 360 ||
    MediaQuery.textScalerOf(context).scale(16) > 19;

class _CaptureActions extends StatelessWidget {
  const _CaptureActions({
    required this.coordinator,
    required this.onCamera,
    required this.onThought,
    required this.onBookmark,
  });

  final AppCoordinator coordinator;
  final VoidCallback onCamera;
  final VoidCallback onThought;
  final VoidCallback onBookmark;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Row(
      children: [
        Expanded(
          child: _CaptureActionButton(
            buttonKey: const Key('product-capture-photo'),
            icon: Icons.camera_alt_outlined,
            label: l10n.photo,
            busy: coordinator.isPending(CaptureAction.camera),
            onTap: coordinator.canStartCaptureAction(CaptureAction.camera)
                ? onCamera
                : null,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _CaptureActionButton(
            buttonKey: const Key('product-capture-thought'),
            icon: Icons.edit_note_rounded,
            label: l10n.note,
            busy: coordinator.isPending(CaptureAction.thought),
            onTap: coordinator.canStartCaptureAction(CaptureAction.thought)
                ? onThought
                : null,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _CaptureActionButton(
            buttonKey: const Key('product-capture-bookmark'),
            icon: Icons.outlined_flag_rounded,
            label: _compactCaptureLabels(context)
                ? l10n.captureHighlightShort
                : l10n.highlight,
            busy: coordinator.isPending(CaptureAction.bookmark),
            onTap: coordinator.canStartCaptureAction(CaptureAction.bookmark)
                ? onBookmark
                : null,
          ),
        ),
      ],
    );
  }
}

class _CaptureDock extends StatelessWidget {
  const _CaptureDock({
    required this.coordinator,
    required this.onCamera,
    required this.onThought,
    required this.onBookmark,
    required this.pauseButton,
    required this.endButton,
  });

  final AppCoordinator coordinator;
  final VoidCallback onCamera;
  final VoidCallback onThought;
  final VoidCallback onBookmark;
  final Widget pauseButton;
  final Widget endButton;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Material(
      color: context.productColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: Border(
        top: BorderSide(
          color: context.productColors.outlineVariant,
          width: 0.5,
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _CaptureActions(
                coordinator: coordinator,
                onCamera: onCamera,
                onThought: onThought,
                onBookmark: onBookmark,
              ),
              const SizedBox(height: ProductMetrics.gutter),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 338),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final pauseWidth = MediaQuery.textScalerOf(context)
                        .scale(104)
                        .clamp(
                          0.0,
                          (constraints.maxWidth - ProductMetrics.gutter) / 2,
                        );
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(width: pauseWidth, child: pauseButton),
                          const SizedBox(width: ProductMetrics.gutter),
                          Expanded(child: endButton),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CaptureActionButton extends StatelessWidget {
  const _CaptureActionButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.busy,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          key: buttonKey,
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(ProductMetrics.controlRadius),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: ProductMetrics.touchTarget,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 10,
                  horizontal: 8,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (busy)
                      const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(
                        icon,
                        size: 20,
                        color: onTap == null
                            ? Theme.of(context).disabledColor
                            : context.productColors.onSurface,
                      ),
                    const SizedBox(height: ProductMetrics.compactGap),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: onTap == null
                            ? Theme.of(context).disabledColor
                            : context.productColors.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecordingStatusPanel extends StatelessWidget {
  const _RecordingStatusPanel({required this.coordinator});

  final AppCoordinator coordinator;

  Future<void> _changeRoute(
    BuildContext context,
    BailianRecording cloud,
    CaptureSnapshot snapshot,
    bool useLocal,
  ) async {
    try {
      await cloud.stopCloudAudio(snapshot, useLocal: useLocal);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.speechCloudControlFailed)));
      }
    }
  }

  String? _status(CaptureSnapshot snapshot, BailianRecording? cloud) {
    if (cloud == null) {
      if (snapshot.recordingOnly) return l10n.recordOnlyState;
      return snapshot.asrMode != 'normal'
          ? l10n.transcriptionUnavailable
          : null;
    }
    if (snapshot.localFromSample != null &&
        cloud.localWorkerActive?.call(snapshot.sessionId) == true) {
      return l10n.speechLocalAfterCloud;
    }
    if (!cloud.isAuthorized(snapshot.sessionId)) return l10n.speechCloudStopped;
    if (snapshot.state == 'paused' || snapshot.state == 'interrupted') {
      return l10n.speechCloudPaused;
    }
    if (cloud.automaticLocal) {
      if (cloud.status == BailianStatus.checkSettings) {
        return l10n.speechAutoLocalRejected;
      }
      return cloud.fallbackExtended
          ? l10n.speechAutoLocalExtended
          : l10n.speechAutoLocal;
    }
    return switch (cloud.status) {
      BailianStatus.connecting => l10n.speechCloudConnecting,
      BailianStatus.live => l10n.speechCloudLive,
      BailianStatus.reconnecting =>
        cloud.fallbackUnavailable
            ? l10n.speechLocalUnavailable
            : l10n.speechCloudReconnecting,
      BailianStatus.checkSettings => l10n.speechCloudCheckSettings,
      BailianStatus.paused => l10n.speechCloudPaused,
    };
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final snapshot = coordinator.capture;
    final cloud = snapshot.bailianRealtime ? coordinator.bailian : null;
    // Pending audio may be covered by on-device catch-up. The reconnect
    // status already explains it. Confirmed gaps appear at their timestamps.
    final gap = cloud?.status == BailianStatus.reconnecting
        ? null
        : cloud?.missingRange;
    final status = _status(snapshot, cloud);
    if (status == null) return const SizedBox.shrink();
    Text label(String value) => Text(
      value,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: context.productColors.onSurfaceVariant,
      ),
    );
    if (cloud == null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: ProductMetrics.inlineGap),
        child: label(status),
      );
    }
    final canSwitch = snapshot.canStop && snapshot.localFromSample == null;
    final keepLocal =
        cloud.automaticLocal && cloud.isAuthorized(snapshot.sessionId);
    Widget controls(
      String message, {
      required bool local,
      required bool stacked,
    }) {
      final actions = <Widget>[
        if (canSwitch && snapshot.cloudStoppedAtSample == null)
          TextButton(
            key: const Key('capture-stop-cloud'),
            onPressed: cloud.changingRoute
                ? null
                : () => _changeRoute(context, cloud, snapshot, local),
            child: Text(
              local ? l10n.speechKeepLocal : l10n.speechStopCloudShort,
              semanticsLabel: local
                  ? l10n.speechKeepLocalLabel
                  : l10n.speechStopCloudUpload,
            ),
          ),
        if (canSwitch && !local && cloud.canUseLocal)
          TextButton(
            key: const Key('capture-switch-local'),
            onPressed: cloud.changingRoute
                ? null
                : () => _changeRoute(context, cloud, snapshot, true),
            child: Text(
              cloud.fallbackUnavailable &&
                      cloud.isAuthorized(snapshot.sessionId)
                  ? l10n.speechRetryLocal
                  : l10n.speechLocalShort,
              semanticsLabel: l10n.speechUseLocalFromNow,
            ),
          ),
      ];

      if (stacked) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            label(message),
            if (actions.isNotEmpty)
              Row(
                children: [
                  for (final button in actions) Flexible(child: button),
                ],
              ),
          ],
        );
      }
      return Row(
        children: [
          Expanded(child: label(message)),
          ...actions,
        ],
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: context.productColors.outlineVariant,
            width: 0.5,
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: ProductMetrics.gutter),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final stacked = constraints.maxWidth < 336 * scale;
            // Measure both routes at the current font scale. Only the active
            // row participates in hit testing, focus and accessibility.
            final stable =
                canSwitch &&
                cloud.hasAutomaticFallback &&
                cloud.isAuthorized(snapshot.sessionId) &&
                !cloud.fallbackUnavailable;
            final bar = stable
                ? IndexedStack(
                    alignment: AlignmentDirectional.centerStart,
                    index: keepLocal ? 1 : 0,
                    children: [
                      controls(
                        keepLocal ? l10n.speechCloudLive : status,
                        local: false,
                        stacked: stacked,
                      ),
                      controls(
                        keepLocal ? status : l10n.speechAutoLocal,
                        local: true,
                        stacked: stacked,
                      ),
                      if (keepLocal ||
                          cloud.status != BailianStatus.reconnecting)
                        controls(
                          l10n.speechCloudReconnecting,
                          local: false,
                          stacked: stacked,
                        ),
                    ],
                  )
                : controls(status, local: keepLocal, stacked: stacked);
            final warning = cloud.saveFailed
                ? l10n.speechCloudSaveFailed
                : gap != null
                ? transcriptionGapLabel(gap.$1, gap.$2)
                : null;
            return ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: ProductMetrics.touchTarget,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  bar,
                  if (warning != null)
                    Padding(
                      padding: const EdgeInsets.only(
                        bottom: ProductMetrics.inlineGap,
                      ),
                      child: Text(
                        warning,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _LiveTimeline extends StatelessWidget {
  const _LiveTimeline({required this.coordinator});
  final AppCoordinator coordinator;

  @override
  Widget build(BuildContext context) {
    if (coordinator.timelineError != null) {
      return _TimelineReadError(onRetry: coordinator.refreshCaptureTimeline);
    }
    if (coordinator.capture.bailianRealtime &&
        coordinator.bailian?.status == BailianStatus.reconnecting) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ProductMetrics.itemGap),
      child: Text(
        coordinator.capture.recordingOnly
            ? context.strings.recordOnlyNotes
            : context
                  .strings
                  .transcriptsPhotosNotesHighlightsAndNecessarySystem,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: context.productColors.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _TimelineReadError extends StatelessWidget {
  const _TimelineReadError({required this.onRetry});

  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Row(
      children: [
        Expanded(child: Text(l10n.couldNotRefreshTheLiveTimelineAudio)),
        TextButton(
          onPressed: () => unawaited(onRetry()),
          child: Text(l10n.retry),
        ),
      ],
    );
  }
}

class _ThoughtDialog extends StatefulWidget {
  const _ThoughtDialog({required this.coordinator, required this.anchor});
  final ThoughtAnchor anchor;

  final AppCoordinator coordinator;

  @override
  State<_ThoughtDialog> createState() => _ThoughtDialogState();
}

class _ThoughtDialogState extends State<_ThoughtDialog> {
  static const maximumCharacters = 4000;
  final _controller = TextEditingController();
  final _focus = FocusNode();
  var _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller
      ..removeListener(_onTextChanged)
      ..dispose();
    super.dispose();
  }

  void _onTextChanged() => setState(() => _error = null);

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final canSave = _controller.text.trim().isNotEmpty && !_saving;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        title: Text(l10n.note),
        content: SizedBox(
          width: 360,
          child: Semantics(
            label: l10n.note,
            child: TextField(
              key: const Key('product-thought-input'),
              controller: _controller,
              focusNode: _focus,
              readOnly: _saving,
              autofocus: true,
              minLines: 3,
              maxLines: 8,
              maxLength: maximumCharacters,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                counterText:
                    _controller.text.characters.length < maximumCharacters - 100
                    ? ''
                    : null,
                errorText: _error,
                errorMaxLines: 3,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('save-product-thought'),
            onPressed: canSave ? _save : null,
            child: Text(_saving ? l10n.saving : l10n.save),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    if (_saving || _controller.text.trim().isEmpty) return;
    _focus.unfocus();
    _controller.clearComposing();
    final text = _controller.text;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await widget.coordinator.addThought(
        text,
        anchor: widget.anchor,
      );
      if (mounted) Navigator.pop(context, result);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = l10n.theNoteWasNotSavedYourText;
      });
      _focus.requestFocus();
    }
  }
}

class _CaptureDirectingView extends StatelessWidget {
  const _CaptureDirectingView({
    required this.hasGaps,
    required this.error,
    required this.onRetry,
  });

  final bool hasGaps;
  final Object? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (error == null)
              const CircularProgressIndicator()
            else
              Icon(
                Icons.error_outline_rounded,
                size: 48,
                color: hasGaps
                    ? context.productColors.tertiary
                    : context.productColors.error,
              ),
            const SizedBox(height: 18),
            Text(
              error == null
                  ? hasGaps
                        ? l10n.continuousContentIsPreservedOpeningDetails
                        : l10n.recordingSafelySavedOpeningDetails
                  : l10n.theRecordingIsSafelySavedButDetails,
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            if (error != null) ...[
              const SizedBox(height: 14),
              FilledButton.icon(
                key: const Key('retry-open-capture-details'),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(l10n.tryOpeningDetailsAgain),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

int _number(Object? value) =>
    value is num ? value.round() : int.tryParse('$value') ?? 0;
