import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_ports.dart';
import '../../core/ai/ai_request.dart';
import '../../core/ai/ai_session_engine.dart';
import '../../l10n/app_localization.dart';
import '../ai_chat_presentation.dart';
import '../ai_formatters.dart';
import '../ai_services.dart';
import '../product_theme.dart';
import '../widgets/ai_answer_sources.dart';
import '../widgets/ai_chat_turn.dart';
import '../widgets/ai_consent_sheet.dart';
import '../widgets/record_gap_notice.dart';
import 'ai_conversation_history_page.dart';
import 'ai_settings_page.dart';

// Preserve the original recording AI entry points for existing callers.
export '../ai_chat_presentation.dart'
    show AiChatModelOption, aiChatModelOptions;
export '../widgets/ai_chat_turn.dart' show AiChatTurn;
export '../widgets/ai_consent_sheet.dart' show AiConsentSheet;
export 'ai_conversation_history_page.dart' show AiConversationHistoryPage;
export 'session_ai_summary_pane.dart' show SessionAiSummaryPane;

/// Full-screen, record-scoped chat. Multiple local conversations share the
/// same immutable record source but never cross into other Sessions.
class SessionAiPage extends StatefulWidget {
  const SessionAiPage({
    super.key,
    required this.sessionId,
    required this.services,
    required this.store,
    this.engine,
    required this.loadSource,
    this.onOpenCitation,
    this._recordTitle,
  });
  final String sessionId;
  final AiServices services;
  final AiDocumentStore store;

  /// Owned by the record page when summary and chat share a workspace.
  final AiSessionEngine? engine;
  final Future<AiSourceSnapshot> Function() loadSource;
  final Future<void> Function(AiCitation)? onOpenCitation;
  final String? _recordTitle;
  String get recordTitle => _recordTitle ?? l10n.currentRecording;
  @override
  State<SessionAiPage> createState() => _SessionAiPageState();
}

class _SessionAiPageState extends State<SessionAiPage>
    with WidgetsBindingObserver {
  late final AiSessionEngine _engine;
  StreamSubscription<void>? _subscription;
  final _question = TextEditingController();
  // Recording-specific drafts live only while this page is open.
  final _drafts = <String, TextEditingValue>{};
  final _scroll = ScrollController();
  final _modelMenu = GlobalKey<PopupMenuButtonState<Object>>();
  AiSourceSnapshot? _source;
  AiSourceVersions? _sourceVersions;
  Map<AiCitation, AiCitation> _chatCues = const {};
  // Retain the requested IDs even if the service temporarily disappears.
  // A missing explicit choice must never become the current default.
  AiChatModelOption? get _selectedModel => AiChatModelOption.selected(
    _engine.catalog,
    AiRunKind.chat,
    serviceId: _currentChat?.serviceId,
    modelProfileId: _currentChat?.modelProfileId,
  );
  String? _conversationId;
  AiConversation? get _currentChat =>
      _engine.document.conversationById(_conversationId);
  var _preparing = false;
  var _allowExit = false;
  var _exitDialogOpen = false;
  var _follow = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _engine =
        widget.engine ??
        widget.services.createDetailEngine(widget.sessionId, widget.store);
    _subscription = _engine.changes.listen((_) {
      if (!mounted) return;
      setState(() {});
      if (_follow) _scrollToLatest();
    });
    unawaited(_load());
  }

  Future<String> _latestOrNewConversation() async =>
      _engine.document.recentConversations.firstOrNull?.id ??
      await _engine.createConversation();

  Future<void> _load() async {
    await _engine.ensureLoaded();
    try {
      final source = await widget.loadSource();
      if (!_engine.loaded) throw AiFailure(l10n.aiHistoryIsNotReady);
      _conversationId = await _latestOrNewConversation();
      if (!mounted) return;
      setState(() {
        _source = source;
        _sourceVersions = AiSourceVersions([source]);
        _chatCues = _sourceVersions!.chatCues(_engine.document.runs);
        _error = null;
      });
      _scrollToLatest();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is AiFailure
              ? error.message
              : l10n.couldNotReadAiConversationsTryAgain,
        );
      }
    }
  }

  void _scrollToLatest() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients && _follow) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  });

  Future<void> _pickChatModel(AiChatModelOption choice) async {
    final id = _conversationId;
    if (id == null || _preparing || _engine.busy || _engine.dirty) return;
    setState(() {
      _preparing = true;
      _error = null;
    });
    try {
      await _engine.configureConversation(
        id,
        serviceId: choice.serviceId,
        modelProfileId: choice.model.id,
        selectedModel: choice.configuration,
      );
    } catch (error) {
      if (mounted) {
        _error = error is AiFailure
            ? error.message
            : l10n.couldNotReadAiConversationsTryAgain;
      }
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  Future<void> _send({String? retryQuestion}) async {
    if (_preparing || _engine.busy || _engine.dirty) return;
    setState(() {
      _preparing = true;
      _error = null;
    });
    try {
      final selected = _selectedModel;
      if (selected == null) throw AiFailure(l10n.chatChooseAvailableModel);
      final source = await widget.loadSource();
      final request = await _engine.prepare(
        source,
        AiRunKind.chat,
        question: retryQuestion ?? _question.text,
        conversationId: _conversationId,
        serviceId: selected.serviceId,
        modelProfileId: selected.model.id,
      );
      if (!mounted) return;
      if (!_engine.matchesChatTarget(request, selected.configuration)) {
        throw AiFailure(l10n.chatTargetChanged);
      }
      final needsConsent = _engine.requiresConsent(request);
      final approved =
          !needsConsent || await AiConsentSheet.confirm(context, request);
      if (!approved || !mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() {
        _conversationId = request.conversationId;
        _source = source;
        _sourceVersions = request.sourceVersions;
        _chatCues = _sourceVersions!.chatCues(_engine.document.runs);
        _preparing = false;
        _follow = true;
      });
      final previousCount = _engine.document.runs.length;
      try {
        await _engine.run(request, consent: true);
      } finally {
        if (mounted && _engine.document.runs.length == previousCount) {
          _conversationId = request.forkedFrom ?? _conversationId;
        }
      }
      if (mounted &&
          _engine.document.runs.length > previousCount &&
          _engine.document.runs.last.status == AiRunStatus.complete &&
          _question.text.trim() == request.question) {
        _question.clear();
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          final message = error is AiFailure
              ? error.message
              : l10n.aiChatFailedTryAgain;
          _error = _selectedModel?.describeFailure(message) ?? message;
        });
      }
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  void _showConversation(String id) {
    if (id == _conversationId) return;
    final current = _currentChat;
    if (current != null && _question.text.isNotEmpty) {
      _drafts[current.id] = _question.value.copyWith(
        composing: TextRange.empty,
      );
    }
    setState(() {
      _conversationId = id;
      _question.value = _drafts.remove(id) ?? TextEditingValue.empty;
      _error = null;
      _follow = true;
    });
    _scrollToLatest();
  }

  Future<void> _newConversation() async {
    try {
      final id = await _engine.createConversation();
      if (mounted) _showConversation(id);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is AiFailure
              ? error.message
              : l10n.couldNotCreateAConversation,
        );
      }
    }
  }

  Future<void> _openHistory() async {
    if (_engine.busy || _preparing) return;
    final selected = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => AiConversationHistoryPage(
          engine: _engine,
          selectedId: _conversationId,
          recordTitle: widget.recordTitle,
        ),
      ),
    );
    if (!mounted) return;
    var target = selected;
    final ids = _engine.document.conversations.map((chat) => chat.id).toSet();
    _drafts.removeWhere((id, _) => !ids.contains(id));
    if (target == null && !ids.contains(_conversationId)) {
      target = await _latestOrNewConversation();
    }
    if (target != null && mounted) _showConversation(target);
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AiSettingsPage(services: widget.services),
      ),
    );
    if (!mounted) return;
    try {
      await _engine.refreshCatalog();
    } catch (_) {
      setState(() => _error = l10n.couldNotReadModelServiceSettingsTry);
    }
  }

  Future<void> _requestExit() async {
    if (_exitDialogOpen) return;
    _exitDialogOpen = true;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.leaveAiChat),
        content: Text(
          _engine.dirty
              ? l10n.someAiContentHasNotBeenSaved
              : l10n.leavingWillStopGenerationTheProviderMay,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.stay),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.leave),
          ),
        ],
      ),
    );
    _exitDialogOpen = false;
    if (approved == true && mounted) {
      _engine.cancel();
      setState(() => _allowExit = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.pop(context);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _engine.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_subscription?.cancel());
    if (widget.engine == null) _engine.dispose();
    _question.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final runs = _engine.document.chatTurnsFor(_conversationId);
    final chat = _currentChat;
    final model = _selectedModel;
    final blocked =
        !_engine.loaded ||
        _engine.busy ||
        _preparing ||
        _engine.dirty ||
        _source == null ||
        _conversationId == null;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return PopScope(
      canPop: _allowExit || (!_engine.busy && !_preparing && !_engine.dirty),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_requestExit());
      },
      child: Scaffold(
        key: const Key('session-ai-page'),
        resizeToAvoidBottomInset: false,
        appBar: AppBar(
          centerTitle: true,
          titleSpacing: 8,
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(1),
            child: Divider(height: 1),
          ),
          title: _AiModelMenu(
            key: const Key('ai-chat-model-menu'),
            menuKey: _modelMenu,
            options: aiChatModelOptions(_engine.catalog),
            selected: model,
            enabled: !blocked,
            onChanged: _pickChatModel,
            onNewChat: _newConversation,
            onOpenSettings: _openSettings,
          ),
          actions: [
            IconButton(
              key: const Key('ai-chat-history'),
              tooltip: l10n.chatHistory,
              onPressed: _openHistory,
              icon: const Icon(Icons.history_rounded),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 8,
                ),
                color: context.productColors.primaryContainer,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      size: 17,
                      color: context.productColors.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.answeringBasedOn(
                          widget.recordTitle.isEmpty
                              ? l10n.untitledRecording
                              : widget.recordTitle,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.productColors.onPrimaryContainer,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_source?.hasGaps == true)
                Padding(
                  padding: EdgeInsets.fromLTRB(18, 2, 18, 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: RecordGapNotice(
                      l10n.thisRecordingHasGapsAnswersCannotCover,
                      key: Key('ai-gap-warning'),
                    ),
                  ),
                ),
              Expanded(
                child: GestureDetector(
                  excludeFromSemantics: true,
                  behavior: HitTestBehavior.opaque,
                  onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                  child: NotificationListener<UserScrollNotification>(
                    onNotification: (notification) {
                      // The final notification carries the reading position
                      // after the drag, including a fling that started at the end.
                      if (notification.depth == 0) {
                        final follow = notification.metrics.extentAfter < 60;
                        if (_follow != follow) setState(() => _follow = follow);
                      }
                      return false;
                    },
                    child: ListView(
                      controller: _scroll,
                      key: const Key('ai-content-scroll'),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(18, 18, 18, 26),
                      children: [
                        if (runs.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 42),
                            child: Column(
                              children: [
                                Container(
                                  width: 46,
                                  height: 46,
                                  decoration: BoxDecoration(
                                    color:
                                        context.productColors.primaryContainer,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.auto_awesome_outlined,
                                    color: context.productColors.primary,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  l10n.askAboutThisRecording,
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 7),
                                Text(
                                  l10n.forExampleWhatWereTheMainPoints,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color:
                                        context.productColors.onSurfaceVariant,
                                    height: 1.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (runs.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: Text(
                              formatChatDate(runs.first.createdAt),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: context.productColors.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        for (final run in runs)
                          AiChatTurn(
                            run: run,
                            onSwitchModel: blocked
                                ? null
                                : () =>
                                      _modelMenu.currentState?.showButtonMenu(),
                            onRetry: model?.canRetry(chat, run) == true
                                ? () => _send(retryQuestion: run.question)
                                : null,
                            sourceChanged:
                                _sourceVersions?.matches(
                                  run.sourceFingerprint,
                                ) ==
                                false,
                            sources: widget.onOpenCitation == null
                                ? null
                                : AiAnswerSources(
                                    run: run,
                                    cues: _chatCues,
                                    currentTitle: (id) => id == widget.sessionId
                                        ? widget.recordTitle
                                        : null,
                                    onOpen: (_, citation) async {
                                      if (citation == null) return;
                                      _follow = false;
                                      await widget.onOpenCitation!(citation);
                                    },
                                  ),
                          ),
                        if (_preparing || _engine.busy)
                          const LinearProgressIndicator(),
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              _error!,
                              key: const Key('ai-error'),
                              style: TextStyle(
                                color: context.productColors.error,
                              ),
                            ),
                          ),
                        if (_engine.saveError != null) ...[
                          Text(
                            _engine.saveError!,
                            style: TextStyle(
                              color: context.productColors.error,
                            ),
                          ),
                          if (_engine.dirty)
                            TextButton(
                              key: const Key('ai-retry-save'),
                              onPressed: _engine.retrySave,
                              child: Text(l10n.retrySavingNoModelCall),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (!_follow)
                TextButton(
                  onPressed: () {
                    setState(() => _follow = true);
                    _scrollToLatest();
                  },
                  child: Text(l10n.jumpToLatest),
                ),
            ],
          ),
        ),
        bottomNavigationBar: AnimatedPadding(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.only(bottom: keyboard),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Container(
                key: const Key('ai-chat-composer'),
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
                decoration: BoxDecoration(
                  color: context.productColors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(
                    ProductMetrics.controlRadius,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('ai-question'),
                            controller: _question,
                            onTapOutside: (_) =>
                                FocusManager.instance.primaryFocus?.unfocus(),
                            enabled: !blocked,
                            minLines: 1,
                            maxLines: 5,
                            maxLength: 4000,
                            textInputAction: TextInputAction.newline,
                            decoration: InputDecoration(
                              hintText: l10n.askAnotherQuestion,
                              counterText: '',
                              filled: false,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              contentPadding: EdgeInsets.symmetric(
                                vertical: 10,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (keyboard > 0) ...[
                          IconButton(
                            key: const Key('ai-dismiss-keyboard'),
                            tooltip: l10n.hideKeyboard,
                            onPressed: () =>
                                FocusManager.instance.primaryFocus?.unfocus(),
                            icon: const Icon(Icons.keyboard_arrow_down_rounded),
                          ),
                          const SizedBox(width: 2),
                        ],
                        if (_engine.busy)
                          IconButton.filledTonal(
                            key: const Key('ai-stop'),
                            tooltip: l10n.stopGenerating,
                            onPressed: _engine.cancel,
                            icon: const Icon(Icons.stop_rounded),
                          )
                        else
                          IconButton.filled(
                            key: const Key('ai-generate'),
                            tooltip: l10n.sendQuestion,
                            onPressed: blocked ? null : _send,
                            icon: const Icon(
                              Icons.arrow_upward_rounded,
                              size: 20,
                            ),
                          ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        l10n.contentWillBeSentToYourSelected,
                        style: TextStyle(
                          fontSize: 12,
                          color: context.productColors.onSurfaceVariant,
                        ),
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

class _AiModelMenu extends StatelessWidget {
  const _AiModelMenu({
    super.key,
    required this.menuKey,
    required this.options,
    required this.selected,
    required this.enabled,
    required this.onChanged,
    required this.onNewChat,
    required this.onOpenSettings,
  });

  final GlobalKey<PopupMenuButtonState<Object>> menuKey;
  final List<AiChatModelOption> options;
  final AiChatModelOption? selected;
  final bool enabled;
  final ValueChanged<AiChatModelOption> onChanged;
  final VoidCallback onNewChat;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    if (options.isEmpty) {
      return Text(l10n.aiChat);
    }
    final value = options.where((item) => item == selected).firstOrNull;
    return PopupMenuButton<Object>(
      key: menuKey,
      enabled: enabled,
      tooltip: l10n.switchModel,
      onSelected: (selection) {
        if (selection is AiChatModelOption) {
          onChanged(selection);
        } else if (selection == 'new') {
          onNewChat();
        } else if (selection == 'settings') {
          onOpenSettings();
        }
      },
      itemBuilder: (_) => [
        for (final option in options)
          PopupMenuItem(
            value: option,
            child: Row(
              children: [
                if (option == value) ...[
                  Icon(
                    Icons.check_rounded,
                    size: 18,
                    color: context.productColors.primary,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(option.label, overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<Object>(
          key: Key('ai-new-chat'),
          value: 'new',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.add_comment_outlined),
            title: Text(l10n.newConversation393),
          ),
        ),
        PopupMenuItem<Object>(
          key: Key('ai-open-settings'),
          value: 'settings',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.tune_rounded),
            title: Text(l10n.manageModelServices),
          ),
        ),
      ],
      child: Container(
        constraints: const BoxConstraints(maxWidth: 184),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        decoration: BoxDecoration(
          color: context.productColors.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: context.productColors.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                value?.model.name ?? l10n.aiHubPickModel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 3),
            const Icon(Icons.expand_more_rounded, size: 18),
          ],
        ),
      ),
    );
  }
}
