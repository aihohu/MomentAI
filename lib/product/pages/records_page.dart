import 'dart:async';

import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/session/session_experience_gateway.dart';
import '../../domain/session/recovery.dart';
import '../../domain/session/session_summary.dart';
import '../ai_services.dart';
import '../app_coordinator.dart';
import '../home_preferences.dart';
import '../local_search.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/home_record_row.dart';
import '../widgets/home_recorder_button.dart';
import '../widgets/search_highlighted_text.dart';

class ProductRecordsPage extends StatefulWidget {
  const ProductRecordsPage({
    super.key,
    this.aiServices,
    required this.coordinator,
    required this.onOpenSession,
    required this.gateway,
    required this.onOpenSearchHit,
    required this.preferences,
    required this.recordLabel,
    required this.recordIcon,
    required this.onAskAi,
    required this.onShareSelection,
    required this.onRecord,
    this.onSelectionModeChanged,
    this.notices = const [],
    this.active = true,
    this.onImport,
    this.onRecover,
  });

  final AiServices? aiServices;
  final AppCoordinator coordinator;
  final ValueChanged<SessionSummary> onOpenSession;
  final SessionExperienceGateway gateway;
  final void Function(SessionSummary, SearchNavigationTarget) onOpenSearchHit;
  final bool active;
  final HomePreferences preferences;
  final List<Widget> notices;
  final String recordLabel;
  final IconData recordIcon;
  final VoidCallback? onRecord;
  final bool Function(List<SessionSummary>) onAskAi;
  final Future<void> Function(List<SessionSummary>) onShareSelection;
  final ValueChanged<bool>? onSelectionModeChanged;
  final VoidCallback? onImport;
  final ValueChanged<RecoveryCandidate>? onRecover;

  @override
  State<ProductRecordsPage> createState() => _ProductRecordsPageState();
}

class _ProductRecordsPageState extends State<ProductRecordsPage> {
  late final RecordsSearchController _search;
  final _queryController = TextEditingController();
  final _resultKeys = <String, GlobalKey>{};
  Timer? _debounce;
  List<SessionSummary>? _lastSessions;
  var _query = '';
  var _waiting = false;
  bool _selecting = false;
  bool _working = false;
  final Set<String> _selected = {};
  String? _revealed;
  (int, int)? _deleteFailure;
  List<SessionSummary> get _sessions => coordinator.hasActiveCapture
      ? coordinator.sessions
            .where((r) => r.sessionId != coordinator.capture.sessionId)
            .toList()
      : coordinator.sessions;
  bool _canChange(SessionSummary s) =>
      coordinator.canDeleteSession(s, widget.gateway);

  AppCoordinator get coordinator => widget.coordinator;

  @override
  void initState() {
    super.initState();
    _search = RecordsSearchController(widget.gateway);
    coordinator.addListener(_sessionsChanged);
    _lastSessions = coordinator.sessions;
  }

  @override
  void didUpdateWidget(covariant ProductRecordsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      _debounce?.cancel();
      _search.cancel();
    } else if (!oldWidget.active) {
      _queueSearch(_query);
    }
  }

  void _sessionsChanged() {
    if (identical(_lastSessions, coordinator.sessions)) return;
    _lastSessions = coordinator.sessions;
    final current = _sessions.map((s) => s.sessionId).toSet();
    _selected.removeWhere((id) => !current.contains(id));
    if (!current.contains(_revealed)) _revealed = null;
    if (widget.active && _query.trim().isNotEmpty) _queueSearch(_query);
  }

  void _queueSearch(String value, {bool forceRead = false}) {
    _debounce?.cancel();
    _search.cancel();
    final refresh = _search.canRefresh(value);
    if (!refresh) _resultKeys.clear();
    setState(() {
      _revealed = null;
      _query = value;
      _waiting = !refresh && value.trim().isNotEmpty;
    });
    if (value.trim().isEmpty) {
      unawaited(_search.search('', const []));
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () async {
      if (!mounted || !widget.active) return;
      if (_waiting) setState(() => _waiting = false);
      final request = _debounce;
      await _search.search(
        value,
        _sessions,
        refresh: refresh,
        forceRead: forceRead,
      );
      if (refresh &&
          mounted &&
          request == _debounce &&
          widget.active &&
          !_selecting) {
        _keepVisibleResult();
      }
    });
  }

  // The scan has published its new rows, but the old frame is still mounted.
  // Anchor to a surviving recording so a rename/deletion above it doesn't move
  // the reader, even when individual rows contain different preview heights.
  void _keepVisibleResult() {
    final ids = _search.results.map((r) => r.session.sessionId).toSet();
    _resultKeys.removeWhere((id, _) => !ids.contains(id));
    GlobalKey? anchor;
    double? top;
    ScrollPosition? position;
    for (final key in _resultKeys.values) {
      final context = key.currentContext;
      if (context == null) continue;
      final scrollable = Scrollable.of(context);
      final viewport = scrollable.context.findRenderObject() as RenderBox?;
      final row = context.findRenderObject() as RenderBox?;
      if (row == null ||
          !row.attached ||
          !row.hasSize ||
          viewport == null ||
          !viewport.attached ||
          !viewport.hasSize) {
        continue;
      }
      final dy = row.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (dy + row.size.height <= 0 ||
          dy >= viewport.size.height ||
          (top != null && top <= dy)) {
        continue;
      }
      anchor = key;
      top = dy;
      position = scrollable.position;
    }
    final previous = top;
    final scroll = position;
    if (anchor == null ||
        previous == null ||
        scroll == null ||
        scroll.pixels <= 0 ||
        scroll.isScrollingNotifier.value) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.active || _selecting) return;
      final context = anchor?.currentContext;
      if (context == null) return;
      final scrollable = Scrollable.of(context);
      if (scrollable.position != scroll || scroll.isScrollingNotifier.value) {
        return;
      }
      final viewport = scrollable.context.findRenderObject() as RenderBox;
      final row = context.findRenderObject() as RenderBox;
      final delta =
          row.localToGlobal(Offset.zero, ancestor: viewport).dy - previous;
      if (delta.abs() > 0.5) {
        scroll.jumpTo(
          (scroll.pixels + delta).clamp(
            scroll.minScrollExtent,
            scroll.maxScrollExtent,
          ),
        );
      }
    });
  }

  Future<void> _refresh() async {
    await coordinator.refresh();
    if (mounted && widget.active) _queueSearch(_query, forceRead: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    coordinator.removeListener(_sessionsChanged);
    _search.dispose();
    _queryController.dispose();
    super.dispose();
  }

  void _setSelection(bool enabled, {String? initial}) {
    if (_working) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selecting = enabled;
      _deleteFailure = null;
      _selected.clear();
      if (initial != null) _selected.add(initial);
      _revealed = null;
    });
    widget.onSelectionModeChanged?.call(enabled);
  }

  List<SessionSummary> get _chosen => _sessions
      .where((s) => _selected.contains(s.sessionId))
      .toList(growable: false);
  void _toggle(SessionSummary item) => setState(() {
    if (!_selected.remove(item.sessionId)) _selected.add(item.sessionId);
  });

  Future<void> _options(SessionSummary session) async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _revealed = null);
    final pinned = widget.preferences.isPinned(session.sessionId);
    final command = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 8,
                ),
                child: Text(
                  session.title.isEmpty
                      ? l10n.untitledRecording
                      : session.title,
                  style: Theme.of(context).textTheme.titleMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.push_pin_outlined),
                title: Text(pinned ? l10n.homeUnpin : l10n.homePin),
                onTap: () => Navigator.pop(context, 'pin'),
              ),
              ListTile(
                leading: const Icon(Icons.checklist_rounded),
                title: Text(l10n.homeSelectRecords),
                onTap: () => Navigator.pop(context, 'select'),
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: Text(l10n.delete353),
                textColor: Theme.of(context).colorScheme.error,
                enabled: _canChange(session),
                onTap: () => Navigator.pop(context, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || !_sessions.any((r) => r.sessionId == session.sessionId)) {
      return;
    }
    switch (command) {
      case 'pin':
        try {
          await widget.preferences.setPinned(session.sessionId, !pinned);
        } catch (_) {
          _message(l10n.homeSavePreferenceError);
        }
      case 'select':
        _setSelection(true, initial: session.sessionId);
      case 'delete':
        await _delete([session]);
    }
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<bool> _confirm(
    List<SessionSummary> records, {
    required bool deleting,
  }) async {
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            scrollable: true,
            title: Text(
              deleting
                  ? (records.length == 1
                        ? l10n.permanentlyDeleteThisRecording
                        : l10n.homeDeleteSelection)
                  : l10n.homeShareSelection,
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(deleting ? l10n.homeDeleteScope : l10n.homeShareScope),
                if (deleting) Text(l10n.storageChatKept),
                const SizedBox(height: 12),
                for (final r in records) ...[
                  Text(
                    r.title.isEmpty ? l10n.untitledRecording : r.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    recordConfirmationDetails(r),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                key: Key(
                  deleting ? 'home-confirm-delete' : 'home-confirm-share',
                ),
                style: deleting
                    ? FilledButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.error,
                      )
                    : null,
                onPressed: () => Navigator.pop(context, true),
                child: Text(deleting ? l10n.delete353 : l10n.homeShare),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _delete(List<SessionSummary> records) async {
    if (_working ||
        coordinator.isBusy ||
        records.isEmpty ||
        records.any((r) => !_canChange(r))) {
      return;
    }
    setState(() => _revealed = null);
    if (!await _confirm(records, deleting: true) || !mounted) return;
    setState(() {
      _working = true;
      _deleteFailure = null;
    });
    late final SessionDeletionResult result;
    try {
      result = await coordinator.deleteSessions(
        records.map((r) => r.sessionId),
        widget.gateway,
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
    if (!mounted) return;
    final remaining = result.remainingIds.length;
    if (remaining == 0) {
      if (_selecting) _setSelection(false);
    } else if (_selecting) {
      setState(() => _deleteFailure = (result.deletedIds.length, remaining));
    } else {
      _message(l10n.homeDeletePartial(result.deletedIds.length, remaining));
    }
  }

  Future<void> _share() async {
    final records = _chosen;
    if (_working ||
        records.isEmpty ||
        !await _confirm(records, deleting: false) ||
        !mounted) {
      return;
    }
    final ids = _sessions.map((s) => s.sessionId).toSet();
    if (records.any((r) => !ids.contains(r.sessionId))) {
      _message(l10n.homeShareFailed);
      return;
    }
    setState(() => _working = true);
    try {
      await widget.onShareSelection(records);
    } catch (_) {
      _message(l10n.homeShareFailed);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  List<T> _pinFirst<T>(List<T> items, String Function(T) id) {
    final pins = widget.preferences.pinnedIds;
    if (pins.isEmpty) return items;
    final remaining = {for (final item in items) id(item): item};
    return [
      for (final key in pins)
        if (remaining.remove(key) case final T item) item,
      ...remaining.values,
    ];
  }

  HomeRecordRow _recordRow(SessionSummary item, bool busy) {
    final id = item.sessionId;
    final draft = coordinator.recoveryCandidates
        .where((c) => c.sessionId == id && c.directory == item.directory)
        .firstOrNull;
    return HomeRecordRow(
      awaitingRecovery: draft != null,
      aiServices: widget.aiServices,
      recordsSnapshot: coordinator.sessions,
      key: ValueKey('home-row-$id'),
      session: item,
      gateway: widget.gateway,
      query: _query,
      pinned: widget.preferences.isPinned(id),
      selecting: _selecting,
      selected: _selected.contains(id),
      busy: busy,
      open: _revealed == id,
      onOpen: () {
        if (_selecting) return _toggle(item);
        if (draft != null && widget.onRecover != null) {
          if (!coordinator.hasActiveCapture && !coordinator.isBusy) {
            widget.onRecover!(draft);
          }
          return;
        }
        widget.onOpenSession(item);
      },
      onOptions: () => _options(item),
      onDelete: _canChange(item) ? () => _delete([item]) : null,
      onReveal: (open) => setState(() => _revealed = open ? id : null),
    );
  }

  Widget _groupedRecords(List<SessionSummary> ordered, bool busy) {
    final now = DateTime.now();
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      sliver: SliverList.builder(
        itemCount: ordered.length,
        itemBuilder: (context, index) {
          final record = ordered[index];
          final previous = index == 0 ? null : ordered[index - 1];
          final pinned = widget.preferences.isPinned(record.sessionId);
          final day = record.startedAt.toLocal();
          final isToday = DateUtils.isSameDay(day, now);
          final startsGroup =
              previous == null ||
              widget.preferences.isPinned(previous.sessionId) != pinned ||
              !pinned &&
                  !DateUtils.isSameDay(day, previous.startedAt.toLocal());
          return Column(
            key: ValueKey('home-item-${record.sessionId}'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (startsGroup)
                Padding(
                  padding: EdgeInsets.only(
                    top: index == 0
                        ? ProductMetrics.inlineGap
                        : ProductMetrics.itemGap,
                  ),
                  child: Semantics(
                    header: true,
                    child: Text(
                      pinned
                          ? l10n.homePinned
                          : homeDayLabel(record.startedAt, now),
                      key: ValueKey('home-group-${record.sessionId}'),
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: pinned || isToday
                            ? context.productColors.primary
                            : context.productColors.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                )
              else
                const Divider(height: 1),
              _recordRow(record, busy),
            ],
          );
        },
      ),
    );
  }

  Widget _searchField(BuildContext context) {
    final theme = Theme.of(context);
    final height = theme.platform == TargetPlatform.iOS
        ? 44.0
        : ProductMetrics.touchTarget;
    return TextField(
      key: const Key('records-search-field'),
      controller: _queryController,
      onChanged: _queueSearch,
      textInputAction: TextInputAction.search,
      style: theme.textTheme.bodyMedium,
      decoration: InputDecoration(
        hintText: l10n.titlesTranscriptsOrNotes,
        isDense: true,
        contentPadding: const EdgeInsetsDirectional.fromSTEB(
          0,
          ProductMetrics.inlineGap,
          ProductMetrics.itemGap,
          ProductMetrics.inlineGap,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(ProductMetrics.controlRadius),
          borderSide: BorderSide.none,
        ),
        prefixIconConstraints: BoxConstraints.tightFor(
          width: 40,
          height: height,
        ),
        prefixIcon: const Icon(
          Icons.search_rounded,
          size: ProductMetrics.iconMedium,
        ),
        suffixIconConstraints: BoxConstraints.tightFor(
          width: ProductMetrics.touchTarget,
          height: height,
        ),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: l10n.clearSearch,
                onPressed: () {
                  _queryController.clear();
                  _queueSearch('');
                },
                icon: const Icon(
                  Icons.close_rounded,
                  size: ProductMetrics.icon,
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    context.strings;
    return ListenableBuilder(
      listenable: Listenable.merge([coordinator, _search, widget.preferences]),
      builder: (context, _) {
        final records = _selecting && _query.trim().isNotEmpty
            ? _search.results.map((e) => e.session).toList()
            : _sessions;
        final ordered = _pinFirst(records, (r) => r.sessionId);
        final matches = _pinFirst(_search.results, (r) => r.session.sessionId);
        final busy = _working || coordinator.isBusy;
        final chosen = _selecting ? _chosen : const <SessionSummary>[];
        final buttonsEnabled = !busy && chosen.isNotEmpty;
        return PopScope(
          canPop: !widget.active || !_selecting,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _selecting && !_working) _setSelection(false);
          },
          child: Column(
            children: [
              AppBar(
                primary: false,
                automaticallyImplyLeading: false,
                centerTitle: true,
                leadingWidth: 64,
                actionsPadding: const EdgeInsetsDirectional.only(
                  end: ProductMetrics.inlineGap,
                ),
                leading: _selecting
                    ? IconButton(
                        tooltip: l10n.cancel,
                        icon: const Icon(Icons.close_rounded),
                        onPressed: _working ? null : () => _setSelection(false),
                      )
                    : IconButton(
                        key: const Key('home-import'),
                        tooltip: coordinator.hasActiveCapture
                            ? l10n.importAfterRecordingEnds
                            : l10n.homeImportFiles,
                        icon: const Icon(Icons.file_download_outlined),
                        onPressed: coordinator.hasActiveCapture || busy
                            ? null
                            : widget.onImport,
                      ),
                title: Text(
                  _selecting
                      ? l10n.homeSelectedCount(_selected.length)
                      : l10n.momentai,
                ),
                actions: [
                  if (!_selecting)
                    IconButton(
                      key: const Key('home-record'),
                      tooltip: widget.recordLabel,
                      onPressed: widget.onRecord,
                      icon: Icon(widget.recordIcon),
                    ),
                ],
              ),
              Expanded(
                child: Stack(
                  children: [
                    RefreshIndicator(
                      onRefresh: _refresh,
                      child: CustomScrollView(
                        key: const PageStorageKey('product-home'),
                        physics: const AlwaysScrollableScrollPhysics(),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        slivers: [
                          if (!_selecting)
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                              sliver: SliverToBoxAdapter(
                                child: _searchField(context),
                              ),
                            ),
                          if (!_selecting)
                            for (final notice in widget.notices)
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  0,
                                  20,
                                  12,
                                ),
                                sliver: SliverToBoxAdapter(child: notice),
                              ),
                          if (!_selecting && _query.trim().isNotEmpty) ...[
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                              sliver: SliverToBoxAdapter(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (_waiting || _search.searching) ...[
                                      const LinearProgressIndicator(),
                                      const SizedBox(height: 8),
                                      Text(
                                        l10n.searchingLocalText(
                                          (_search.scannedCount).toString(),
                                          (_search.totalCount).toString(),
                                        ),
                                      ),
                                    ] else
                                      Text(
                                        l10n.matchingRecordingsRefinedTextFirstOtherwiseThe(
                                          (_search.results.length).toString(),
                                        ),
                                      ),
                                    if (_search.failedCount > 0 && !_waiting)
                                      TextButton.icon(
                                        key: const Key('records-search-retry'),
                                        onPressed: () => _queueSearch(_query),
                                        icon: const Icon(
                                          Icons.warning_amber_rounded,
                                        ),
                                        label: Text(
                                          l10n.couldNotReadContentInRecordingsResults(
                                            (_search.failedCount).toString(),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            if (!_waiting &&
                                !_search.searching &&
                                _search.results.isEmpty)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Text(
                                    l10n.noMatchingContentTryAnotherKeyword,
                                  ),
                                ),
                              ),
                            if (!_waiting)
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  0,
                                  20,
                                  32,
                                ),
                                sliver: SliverList.separated(
                                  itemCount: matches.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 12),
                                  itemBuilder: (context, index) {
                                    final result = matches[index];
                                    return _SearchResultCard(
                                      key: _resultKeys.putIfAbsent(
                                        result.session.sessionId,
                                        GlobalKey.new,
                                      ),
                                      result: result,
                                      query: _query,
                                      header: _recordRow(result.session, busy),
                                      onHit: (hit) {
                                        FocusScope.of(context).unfocus();
                                        widget.onOpenSearchHit(
                                          result.session,
                                          SearchNavigationTarget(
                                            query: _query,
                                            playbackId:
                                                hit.playbackItem?.playbackId,
                                            matchStart: hit.range.start,
                                            onRevalidated: (current) {
                                              if (mounted &&
                                                  (current?.identity !=
                                                          hit.identity ||
                                                      current?.text !=
                                                          hit.text)) {
                                                _search.invalidateHit(hit);
                                              }
                                            },
                                          ),
                                        );
                                      },
                                    );
                                  },
                                ),
                              ),
                          ] else if (records.isEmpty)
                            const SliverToBoxAdapter(child: _EmptyRecords())
                          else
                            _groupedRecords(ordered, busy),
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height:
                                  !_selecting && widget.preferences.showRecorder
                                  ? 88
                                  : 16,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!_selecting &&
                        widget.preferences.showRecorder &&
                        MediaQuery.viewInsetsOf(context).bottom == 0)
                      Positioned.fill(
                        child: HomeRecorderButton(
                          preferences: widget.preferences,
                          label: widget.recordLabel,
                          icon: widget.recordIcon,
                          onPressed: widget.onRecord,
                        ),
                      ),
                  ],
                ),
              ),
              if (_deleteFailure case (final done, final remaining))
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(l10n.homeDeletePartial(done, remaining)),
                  ),
                ),
              if (_selecting)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Row(
                      children: [
                        for (final entry in [
                          (
                            Icons.ios_share_rounded,
                            l10n.homeShare,
                            buttonsEnabled ? _share : null,
                          ),
                          (
                            Icons.auto_awesome_rounded,
                            l10n.homeAskAi,
                            buttonsEnabled
                                ? () {
                                    if (widget.onAskAi(_chosen)) {
                                      _setSelection(false);
                                    }
                                  }
                                : null,
                          ),
                          (
                            Icons.delete_outline_rounded,
                            l10n.delete353,
                            buttonsEnabled && chosen.every(_canChange)
                                ? () => _delete(_chosen)
                                : null,
                          ),
                        ])
                          Expanded(
                            child: TextButton(
                              onPressed: entry.$3,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(entry.$1),
                                  Text(entry.$2, textAlign: TextAlign.center),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SearchResultCard extends StatelessWidget {
  const _SearchResultCard({
    super.key,
    required this.result,
    required this.query,
    required this.header,
    required this.onHit,
  });

  final SessionSearchResult result;
  final String query;
  final Widget header;
  final ValueChanged<RecordSearchHit> onHit;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.productColors.outlineVariant),
        ),
      ),
      key: ValueKey('search-session-${result.session.sessionId}'),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Text(
              l10n.matches(
                (result.titleMatches.length + result.contentMatchCount)
                    .toString(),
                result.session.recoveryGapUnconfirmed
                    ? ' · ${l10n.recoveryInterrupted}'
                    : result.session.showAudioGapWarning
                    ? l10n.recordingHasGaps
                    : '',
              ),
            ),
            for (final hit in result.previewHits)
              ListTile(
                key: ValueKey(
                  'search-hit-${result.session.sessionId}-${hit.identity}',
                ),
                contentPadding: EdgeInsets.zero,
                title: SearchHighlightedText(
                  hit.preview,
                  query: query,
                  maxLines: 3,
                ),
                subtitle: Text(
                  hit.playbackItem == null
                      ? hit.sourceLabel
                      : '${hit.sourceLabel} · ${formatDuration(hit.playbackItem!.atMs)}',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => onHit(hit),
              ),
            if (result.contentMatchCount > result.previewHits.length)
              TextButton(
                onPressed: () => onHit(result.previewHits.first),
                child: Text(
                  l10n.viewAllContentMatchesInTheRecording(
                    (result.contentMatchCount).toString(),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _EmptyRecords extends StatelessWidget {
  const _EmptyRecords();

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.library_music_outlined,
              size: 32,
              color: context.productColors.onSurfaceVariant,
            ),
            const SizedBox(height: ProductMetrics.gutter),
            Text(
              l10n.noLocalRecordingsYet,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              l10n.completedRecordingsWillAppearHereByDate,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
