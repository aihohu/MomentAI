import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/session/session_experience_gateway.dart';
import '../../domain/session/session_summary.dart';
import '../../domain/transcript/refined_full_text.dart';
import '../ai_services.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../recording_summary_text.dart';
import 'search_highlighted_text.dart';
import 'session_content_counts.dart';

/// A physical left swipe reveals the destructive action. Only the button can delete.
class HomeRecordRow extends StatefulWidget {
  const HomeRecordRow({
    super.key,
    required this.session,
    required this.gateway,
    this.aiServices,
    this.recordsSnapshot,
    this.awaitingRecovery = false,
    this.query = '',
    required this.pinned,
    required this.selecting,
    required this.selected,
    required this.busy,
    required this.open,
    required this.onReveal,
    required this.onOpen,
    required this.onOptions,
    required this.onDelete,
  });
  final SessionSummary session;
  final bool awaitingRecovery;
  final AiServices? aiServices;
  final List<SessionSummary>? recordsSnapshot;
  final SessionExperienceGateway gateway;
  final String query;
  final bool pinned, selecting, selected, busy, open;
  final ValueChanged<bool> onReveal;
  final VoidCallback onOpen, onOptions;
  final VoidCallback? onDelete;

  @override
  State<HomeRecordRow> createState() => _HomeRecordRowState();
}

class _HomeRecordRowState extends State<HomeRecordRow>
    with SingleTickerProviderStateMixin {
  static const extent = 88.0;
  late final AnimationController _slide;
  bool _dragging = false;
  bool _awaitingTranscript = false;
  bool _hasLocalFullText = false;
  int _statusRequest = 0;

  String _overview = '';
  int _overviewRequest = 0;

  Future<void> _readOverview() async {
    final revision = ++_overviewRequest;
    final services = widget.aiServices;
    if (services == null) return;
    final session = widget.session;
    var overview = '';
    try {
      final document = await services
          .documentStore(session.directory)
          .read(session.sessionId);
      overview = latestRecordingSummary(document)?.preview ?? '';
    } catch (_) {
      // Reading an optional summary must not hide a recording.
    }
    if (mounted && revision == _overviewRequest && overview != _overview) {
      setState(() => _overview = overview);
    }
  }

  // A file-only or audio-only recording can have a post-transcript without
  // any live SQLite rows. Check visible zero-count rows once per snapshot.
  Future<void> _readTranscriptStatus() async {
    final r = widget.session, revision = ++_statusRequest;
    _awaitingTranscript = false;
    _hasLocalFullText = false;
    if (r.status != SessionStatus.completed ||
        r.hasConfirmedGaps ||
        (!r.hasTranscriptionGaps && r.transcriptCount != 0) ||
        (widget.gateway.gapRepairs?.running(r.sessionId) ?? false)) {
      return;
    }
    try {
      final snapshot = await widget.gateway.fullTextRefinement(r.directory);
      if (!mounted || revision != _statusRequest) return;
      final document = snapshot.document;
      // A previous full-text pass does not prove that it covered a live gap.
      if (r.hasTranscriptionGaps &&
          snapshot.status == FullTextRefinementStatus.ready &&
          document != null &&
          document.sessionId == r.sessionId &&
          document.sourceAudioSamples == r.durationSamples &&
          document.localFromSample == null &&
          document.fullText.trim().isNotEmpty) {
        setState(() => _hasLocalFullText = true);
      } else if (!r.hasTranscriptionGaps &&
          snapshot.status == FullTextRefinementStatus.unavailable) {
        setState(() => _awaitingTranscript = true);
      }
    } catch (_) {
      /* A read error cannot establish whether text is available. */
    }
  }

  @override
  void initState() {
    super.initState();
    _readTranscriptStatus();
    _readOverview();
    _slide = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      value: widget.open ? 1 : 0,
    );
  }

  @override
  void didUpdateWidget(covariant HomeRecordRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session ||
        oldWidget.gateway != widget.gateway) {
      _readTranscriptStatus();
    }
    if (oldWidget.session != widget.session ||
        oldWidget.aiServices != widget.aiServices ||
        !identical(oldWidget.recordsSnapshot, widget.recordsSnapshot)) {
      _readOverview();
    }
    if (oldWidget.open != widget.open ||
        oldWidget.selecting != widget.selecting) {
      if (widget.selecting || !widget.open) _dragging = false;
      if (!_dragging) _settle(widget.open && !widget.selecting);
    }
  }

  void _settle(bool open) {
    _slide.animateTo(
      open ? 1 : 0,
      curve: Curves.easeOutCubic,
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : null,
    );
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  Widget _metadata(BuildContext context, String label) {
    final session = widget.session;
    final sourceIcon = session.importedFromSessionId.isNotEmpty
        ? Icons.inventory_2_outlined
        : session.isAudioImport
        ? Icons.audio_file_outlined
        : Icons.graphic_eq_rounded;
    final color = context.productColors.onSurfaceVariant;
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: ProductMetrics.itemGap,
        runSpacing: ProductMetrics.compactGap,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(sourceIcon, size: ProductMetrics.iconSmall, color: color),
              const SizedBox(width: ProductMetrics.compactGap),
              Flexible(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w400,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          if (session.anchorCount > 0) SessionContentCounts(session: session),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final dated = sessionDateLabel(s);
    final date = s.startedAt.toLocal();
    final showDate = widget.pinned || widget.query.trim().isNotEmpty;
    final time = DateFormat.Hm(l10n.localeName).format(date);
    final useTimeTitle =
        !showDate &&
        !s.isAudioImport &&
        s.importedFromSessionId.isEmpty &&
        isDefaultSessionTitle(s.title, date);
    final savedTitle = s.title.isEmpty ? l10n.untitledRecording : s.title;
    final title = useTimeTitle ? l10n.homeRecordingAtTime(time) : savedTitle;
    final canSlide =
        !widget.selecting && widget.onDelete != null && !widget.busy;
    final duration = formatDuration(s.durationMs);
    final meta = [
      sessionSourceLabel(s),
      s.durationMs < Duration.millisecondsPerHour
          ? duration.substring(3)
          : duration,
      if (_awaitingTranscript && !s.hasTranscriptionGaps)
        l10n.homeAwaitingTranscript,
      if (widget.awaitingRecovery)
        l10n.awaitingRecordingRecovery
      else if (s.status != SessionStatus.completed &&
          s.status != SessionStatus.completedWithGaps)
        sessionStatusLabel(s.status),
    ].join(' · ');
    final repairing = widget.gateway.gapRepairs?.running(s.sessionId) ?? false;
    final gaps = [
      if (repairing)
        (Icons.subtitles_outlined, l10n.homeRepairingText)
      else if (s.hasTranscriptionGaps)
        (
          Icons.subtitles_off_outlined,
          _hasLocalFullText
              ? l10n.homeGapWithLocalText
              : l10n.homeRealtimeTextGap,
        ),
      if (s.recoveryGapUnconfirmed)
        (Icons.history_rounded, l10n.recoveryInterrupted)
      else if (s.showAudioGapWarning)
        (Icons.volume_off_outlined, l10n.homeOriginalAudioGap),
    ];
    Color noticeColor(IconData icon) => icon == Icons.subtitles_outlined
        ? context.productColors.primary
        : context.productColors.tertiary;
    final counts = [
      if (s.imageCount > 0) l10n.photos858(s.imageCount.toString()),
      if (s.thoughtCount > 0) l10n.notes(s.thoughtCount.toString()),
      if (s.bookmarkCount > 0) l10n.highlights(s.bookmarkCount.toString()),
    ].join(' · ');
    final readableDate = showDate
        ? formatSessionDate(date, includeYear: date.year != DateTime.now().year)
        : time;
    final label = [
      if (widget.pinned) l10n.homePinned,
      title,
      dated,
      if (_overview.isNotEmpty) _overview,
      meta,
      for (final warning in gaps) warning.$2,
      if (counts.isNotEmpty) counts,
      if (s.transcriptCount > 0)
        l10n.transcriptEntries(s.transcriptCount.toString()),
    ].join(', ');
    final VoidCallback? activate = widget.busy
        ? null
        : widget.open
        ? () => widget.onReveal(false)
        : widget.onOpen;
    final VoidCallback? showOptions = widget.selecting || widget.busy
        ? null
        : widget.onOptions;
    final row = Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Semantics(
        button: true,
        selected: widget.selecting ? widget.selected : null,
        label: label,
        enabled: !widget.busy,
        onTap: activate,
        onLongPress: showOptions,
        child: CallbackShortcuts(
          bindings: {
            if (canSlide)
              const SingleActivator(LogicalKeyboardKey.delete): () =>
                  widget.onReveal(true),
            if (widget.open)
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  widget.onReveal(false),
            if (showOptions != null) ...{
              const SingleActivator(LogicalKeyboardKey.contextMenu):
                  showOptions,
              const SingleActivator(LogicalKeyboardKey.f10, shift: true):
                  showOptions,
            },
          },
          child: ExcludeSemantics(
            child: InkWell(
              key: ValueKey('product-session-${s.sessionId}'),
              onTap: activate,
              onLongPress: showOptions,
              onSecondaryTap: showOptions,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: ProductMetrics.itemGap,
                ),
                child: Row(
                  children: [
                    if (widget.selecting)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 12),
                        child: Icon(
                          widget.selected
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                          color: widget.selected
                              ? context.productColors.primary
                              : context.productColors.onSurfaceVariant,
                        ),
                      ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              if (widget.pinned)
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: ProductMetrics.compactGap,
                                  ),
                                  child: Icon(
                                    Icons.push_pin_rounded,
                                    size: ProductMetrics.iconSmall,
                                    color: context.productColors.primary,
                                  ),
                                ),
                              Expanded(
                                child: SearchHighlightedText(
                                  title,
                                  query: widget.query,
                                  maxLines: 2,
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                ),
                              ),
                              if (!useTimeTitle && !showDate) ...[
                                const SizedBox(width: ProductMetrics.itemGap),
                                Text(
                                  time,
                                  style: Theme.of(context).textTheme.labelMedium
                                      ?.copyWith(
                                        fontWeight: FontWeight.w400,
                                        color: context
                                            .productColors
                                            .onSurfaceVariant,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                ),
                              ],
                            ],
                          ),
                          if (_overview.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: ProductMetrics.compactGap,
                              ),
                              child: Text(
                                _overview,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: context
                                          .productColors
                                          .onSurfaceVariant,
                                    ),
                              ),
                            ),
                          const SizedBox(height: ProductMetrics.inlineGap),
                          _metadata(
                            context,
                            showDate ? '$readableDate · $meta' : meta,
                          ),
                          for (final warning in gaps)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Row(
                                children: [
                                  Icon(
                                    warning.$1,
                                    size: 16,
                                    color: noticeColor(warning.$1),
                                  ),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      warning.$2,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: noticeColor(warning.$1),
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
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
    return TapRegion(
      enabled: widget.open,
      onTapOutside: (_) => widget.onReveal(false),
      child: ClipRect(
        child: Stack(
          children: [
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: extent,
              child: AnimatedBuilder(
                animation: _slide,
                builder: (context, child) => Offstage(
                  offstage: _slide.isDismissed && !widget.open,
                  child: child,
                ),
                child: IgnorePointer(
                  ignoring: !widget.open,
                  child: ExcludeSemantics(
                    excluding: !widget.open,
                    child: Material(
                      color: Theme.of(context).colorScheme.error,
                      child: InkWell(
                        key: ValueKey('home-delete-${s.sessionId}'),
                        onTap: canSlide ? widget.onDelete : null,
                        child: Center(
                          child: Text(
                            l10n.delete353,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.onError,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            GestureDetector(
              excludeFromSemantics: true,
              onHorizontalDragStart: canSlide
                  ? (_) {
                      _slide.stop();
                      setState(() => _dragging = true);
                    }
                  : null,
              onHorizontalDragUpdate: canSlide
                  ? (e) => _slide.value =
                        (_slide.value - (e.primaryDelta ?? 0) / extent)
                            .clamp(0, 1)
                            .toDouble()
                  : null,
              onHorizontalDragCancel: canSlide
                  ? () {
                      setState(() => _dragging = false);
                      _settle(widget.open);
                    }
                  : null,
              onHorizontalDragEnd: canSlide
                  ? (e) {
                      final v = e.primaryVelocity ?? 0;
                      final open = v.abs() > 300 ? v < 0 : _slide.value > .45;
                      setState(() => _dragging = false);
                      widget.onReveal(open);
                      _settle(open);
                    }
                  : null,
              child: AnimatedBuilder(
                animation: _slide,
                child: row,
                builder: (context, child) => Transform.translate(
                  offset: Offset(-extent * _slide.value, 0),
                  child: child,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
