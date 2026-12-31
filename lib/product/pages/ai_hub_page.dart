import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_presets.dart';
import '../../core/ai/ai_request.dart';
import '../../core/ai/ai_session_engine.dart';
import '../../domain/session/session_summary.dart';
import '../../l10n/app_localization.dart';
import '../ai_chat_presentation.dart';
import '../ai_services.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/ai_answer_sources.dart';
import '../widgets/ai_chat_turn.dart';
import '../widgets/dialog_destructive_action.dart';
import '../widgets/rename_conversation_dialog.dart';
import 'ai_settings_page.dart';

part 'ai_hub_sheets.dart';
part 'chat_message_field.dart';

class AiHubPage extends StatefulWidget {
  const AiHubPage({
    super.key,
    required this.services,
    required this.recordings,
    required this.loadSource,
    this.engine,
    this.initialRecords,
    this.active = true,
    this.onOpenRecord,
    this.onReturnToRecord,
    this.onShareText,
  });

  final AiServices services;
  final AiSessionEngine? engine;
  final List<SessionSummary> recordings;
  final List<SessionSummary>? initialRecords;
  final Future<AiSourceSnapshot> Function(String sessionId) loadSource;
  final Future<void> Function(SessionSummary, {AiCitation? citation})?
  onOpenRecord;
  final VoidCallback? onReturnToRecord;
  final Future<void> Function(String)? onShareText;
  final bool active;

  @override
  State<AiHubPage> createState() => AiHubPageState();
}

String _recordName(SessionSummary record) =>
    record.title.trim().isEmpty ? l10n.untitledRecording : record.title;

class AiHubPageState extends State<AiHubPage> with WidgetsBindingObserver {
  late final AiSessionEngine _engine =
      widget.engine ?? widget.services.createChatEngine();
  final _shell = GlobalKey<ScaffoldState>();
  final _modelMenu = GlobalKey<PopupMenuButtonState<Object>>();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  StreamSubscription<void>? _subscription;
  Timer? _debounce;
  Future<void>? _writing;
  String? _id, _serviceId, _modelId, _error;
  Map<String, String> _scope = {};
  bool _changing = false, _sending = false, _follow = true;
  bool _exiting = false, _allowExit = false;
  bool _draftEdited = false;
  bool _openingSource = false;
  Future<void>? _opening;
  int _sourceCheck = 0;
  Map<AiCitation, AiCitation> _chatCues = const {};
  Set<String> _sourceVersions = const {};
  String? _displayedSourceVersion;
  static final _storedDigest = RegExp(r'^[a-f0-9]{64}$');

  AiConversation? get _current => _engine.document.conversationById(_id);
  List<AiRun> get _runs => _engine.document.chatTurnsFor(_id);
  AiChatModelOption? get _model => AiChatModelOption.selected(
    _engine.catalog,
    AiRunKind.chat,
    serviceId: _serviceId,
    modelProfileId: _modelId,
  );

  bool get _blocked =>
      _changing ||
      _sending ||
      !_engine.loaded ||
      _engine.dirty ||
      (_engine.busy && _writing == null);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.active) _activate();
  }

  @override
  void didUpdateWidget(AiHubPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _activate();
    }
    if (widget.active &&
        (!oldWidget.active ||
            !identical(oldWidget.recordings, widget.recordings))) {
      unawaited(_checkAnswerSources());
    }
    if (!widget.active && oldWidget.active) {
      _sourceCheck++;
      _sourceVersions = const {};
      _chatCues = const {};
      _persistInBackground();
      _engine.invalidatePreparedChat();
    }
  }

  void _activate() {
    if (_subscription == null) {
      _subscription = _engine.changes.listen((_) {
        if (!mounted) return;
        if (_id != null &&
            !_changing &&
            !_sending &&
            !_draftEdited &&
            _writing == null) {
          final conversation = _current;
          if (conversation == null) {
            _select(null);
          } else {
            _scope = conversation.records;
            _serviceId = conversation.serviceId;
            _modelId = conversation.modelProfileId;
            if (_input.text != conversation.draft) {
              _input.text = conversation.draft;
            }
          }
        }
        setState(() {});
        if (_sending && _follow) _toLatest();
      });
      _opening = _load();
    } else if (_engine.loaded && !_engine.busy) {
      unawaited(_refreshModels());
    }
  }

  Future<void> _refreshModels() async {
    try {
      await _engine.refreshCatalog();
    } catch (_) {
      _showError(l10n.couldNotReadModelServiceSettingsTry);
    }
  }

  Future<void> _load() async {
    await _engine.ensureLoaded();
    if (!mounted) return;
    final initial = widget.initialRecords;
    if (initial != null) {
      _scope = {for (final r in initial) r.sessionId: _recordName(r)};
      unawaited(_checkAnswerSources());
    }
    if (!_engine.loaded) {
      _showError(_engine.loadError ?? l10n.aiHistoryIsNotReady);
    }
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.active) {
      unawaited(_checkAnswerSources());
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _persistInBackground();
      if (_sending) _engine.cancel();
      _engine.invalidatePreparedChat();
    }
  }

  void _showError(String message) {
    if (mounted) setState(() => _error = message);
  }

  String _failure(Object error, String fallback) =>
      error is AiFailure ? error.message : fallback;
  void _toLatest() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients && _follow) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  });
  void _edited(String value) {
    setState(() {
      _draftEdited = true;
      _error = null;
    });
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), _persistInBackground);
  }

  void _persistInBackground() {
    if (_sending || _changing || !_engine.loaded) return;
    unawaited(
      _flushDraft().catchError((Object error) {
        _showError(_failure(error, l10n.aiHubSaveDraftFailed));
      }),
    );
  }

  bool get _draftAtCapacity =>
      _id == null &&
      _draftEdited &&
      _input.text.isNotEmpty &&
      _engine.document.conversations.length >= aiMaximumConversations;

  Future<void> _flushDraft({bool allowPending = false}) async {
    _debounce?.cancel();
    while (_writing != null) {
      await _writing;
    }
    if (!mounted || !_engine.loaded || !_draftEdited) return;
    if (_draftAtCapacity) {
      if (allowPending) return;
      throw AiFailure(l10n.aiHubDraftLimit);
    }
    final text = _input.text;
    if ((_id == null && text.isEmpty) || _current?.draft == text) {
      _draftEdited = false;
      return;
    }
    final work = _saveDraft(text);
    _writing = work;
    try {
      await work;
    } finally {
      if (identical(_writing, work)) _writing = null;
    }
  }

  Future<void> _saveDraft(String text) async {
    final id =
        _id ??
        await _engine.createConversation(
          records: _scope,
          serviceId: _serviceId,
          modelProfileId: _modelId,
        );
    _id = id;
    await _engine.saveDraft(id, text);
    if (mounted && _input.text == text) _draftEdited = false;
  }

  Future<void> _edit(
    Future<void> Function() change, {
    bool allowPending = false,
  }) async {
    if (!mounted || _changing || _sending) return;
    setState(() {
      _changing = true;
      _error = null;
    });
    try {
      await _opening;
      if (!_engine.loaded ||
          _engine.dirty ||
          _engine.busy && _writing == null) {
        throw AiFailure(l10n.aiIsProcessingOrDataIsNot);
      }
      await _flushDraft(allowPending: allowPending);
      if (mounted) await change();
    } catch (e) {
      _showError(_failure(e, l10n.couldNotReadAiConversationsTryAgain));
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  void _select(
    AiConversation? chat, {
    Map<String, String>? records,
    String? service,
    String? model,
    String? draft,
  }) {
    _engine.invalidatePreparedChat();
    _id = chat?.id;
    _scope = chat?.records ?? records ?? {};
    _serviceId = chat?.serviceId ?? service;
    _modelId = chat?.modelProfileId ?? model;
    _input.text = draft ?? chat?.draft ?? '';
    _draftEdited = draft != null && draft != (chat?.draft ?? '');
    _follow = true;
    _error = null;
    _sourceVersions = const {};
    _chatCues = const {};
    _displayedSourceVersion = null;
    unawaited(_checkAnswerSources());
    _toLatest();
  }

  Future<List<AiSourceSnapshot>> _readLinkedSources(
    Map<String, String> records, {
    int? check,
  }) async {
    if (records.keys.any((id) => _linkedRecord(id) == null)) {
      throw AiFailure(l10n.aiHubMissing);
    }
    final sources = <AiSourceSnapshot>[];
    for (final entry in records.entries) {
      if (!mounted ||
          !widget.active ||
          (check != null && check != _sourceCheck) ||
          _linkedRecord(entry.key) == null) {
        throw AiFailure(l10n.aiHubMissing);
      }
      final source = await widget.loadSource(entry.key);
      if (source.sessionId != entry.key) throw AiFailure(l10n.aiHubMissing);
      if (source.text.trim().isEmpty) {
        throw AiFailure('${entry.value} · ${l10n.aiHubNoText}');
      }
      sources.add(source);
    }
    return sources;
  }

  Future<void> _checkAnswerSources() async {
    final check = ++_sourceCheck;
    if (!widget.active || _scope.isEmpty) return;
    Set<String> versions = const {};
    Map<AiCitation, AiCitation> cues = const {};
    try {
      final sources = await _readLinkedSources(_scope, check: check);
      if (!mounted || check != _sourceCheck) return;
      final checked = AiSourceVersions(sources);
      versions = checked.all;
      cues = checked.chatCues(_runs);
      _displayedSourceVersion ??= checked.current;
    } catch (_) {
      // A missing or temporarily unreadable source cannot establish a change.
    }
    if (mounted &&
        check == _sourceCheck &&
        (!setEquals(versions, _sourceVersions) ||
            !mapEquals(cues, _chatCues))) {
      setState(() {
        _sourceVersions = versions;
        _chatCues = cues;
      });
    }
  }

  bool get changingOrSending => _changing || _sending;

  SessionSummary? _linkedRecord(String id) => _scope.containsKey(id)
      ? widget.recordings.where((r) => r.sessionId == id).firstOrNull
      : null;

  Future<void> _openAnswerSource(String id, AiCitation? citation) async {
    if (_openingSource) return;
    final record = _linkedRecord(id);
    if (record == null) {
      _showError(l10n.aiHubMissing);
      return;
    }
    _openingSource = true;
    _follow = false;
    try {
      await widget.onOpenRecord!(record, citation: citation);
    } finally {
      _openingSource = false;
      if (mounted && widget.active) await _checkAnswerSources();
    }
  }

  Future<void> startWithRecord(SessionSummary record) =>
      startWithRecords([record]);
  Future<void> startWithRecords(List<SessionSummary> records) async {
    if (_subscription == null) _activate();
    await _edit(
      () async => _select(
        null,
        records: {for (final r in records) r.sessionId: _recordName(r)},
      ),
    );
  }

  Future<void> _setScope(Map<String, String> records) async {
    if (mapEquals(_scope, records)) return;
    await _edit(() async {
      final draft = _input.text;
      if (_id == null || _runs.isNotEmpty) {
        _select(
          null,
          records: records,
          service: _serviceId,
          model: _modelId,
          draft: draft,
        );
        if (draft.isNotEmpty) await _flushDraft();
      } else {
        await _engine.configureConversation(
          _id!,
          records: records,
          serviceId: _serviceId,
          modelProfileId: _modelId,
        );
        if (mounted) _select(_current);
      }
    });
  }

  Future<void> _pickScope() async {
    final options = widget.recordings
        .where(
          (r) =>
              r.status == SessionStatus.completed ||
              r.status == SessionStatus.completedWithGaps,
        )
        .toList();
    final picked = await Navigator.of(context).push<Map<String, String>>(
      MaterialPageRoute(
        builder: (_) => _ScopePicker(
          records: options,
          selected: _scope,
          loadSource: widget.loadSource,
        ),
      ),
    );
    if (picked != null && mounted) {
      await _setScope(picked);
    }
  }

  Future<void> _configureService() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AiSettingsPage(services: widget.services),
      ),
    );
    if (mounted) await _refreshModels();
  }

  Future<bool> _canUseService(String? id) async {
    final profile = _engine.catalog.services
        .where((v) => v.id == id)
        .firstOrNull;
    if (profile == null) return true;
    final status = widget.services.availability(
      profile.presetId,
      baseUrl: profile.baseUrl,
    );
    if (status == AiServiceAvailability.available) return true;
    FocusManager.instance.primaryFocus?.unfocus();
    // A compatibility template may still point at an official, region-limited endpoint.
    final inferred = inferAiPreset(profile.baseUrl);
    final info = widget.services.availability(inferred) == status
        ? inferred
        : profile.presetId;
    final switchModel = await showAiAvailability(
      context,
      aiPreset(info),
      status,
      offerAnotherModel: true,
    );
    if (switchModel && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active) _modelMenu.currentState?.showButtonMenu();
      });
    }
    return false;
  }

  Future<void> _pickChatModel(AiChatModelOption? model) async {
    final choice =
        model ?? AiChatModelOption.selected(_engine.catalog, AiRunKind.chat);
    if (choice == null) {
      _showError(l10n.chatChooseAvailableModel);
      return;
    }
    if (!await _canUseService(choice.serviceId) || !mounted) return;
    await _edit(() async {
      final id = _id;
      if (id != null) {
        await _engine.configureConversation(
          id,
          serviceId: model?.serviceId,
          modelProfileId: model?.model.id,
          selectedModel: choice.configuration,
        );
      }
      if (!mounted) return;
      _serviceId = model?.serviceId;
      _modelId = model?.model.id;
    });
  }

  Future<void> _send(
    AiChatModelOption? selected, {
    String? retryQuestion,
  }) async {
    final question = retryQuestion ?? _input.text;
    if (_blocked || question.trim().isEmpty) return;
    if (selected == null) {
      _showError(l10n.aiHubNoModel);
      return;
    }
    final reviewedSource = _displayedSourceVersion;
    final chatRevision = _engine.chatRevision;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final displayed = selected.configuration;
      await _flushDraft();
      if (!mounted ||
          !widget.active ||
          !await _canUseService(selected.serviceId)) {
        return;
      }
      final id = _id ??= await _engine.createConversation(
        records: _scope,
        serviceId: _serviceId,
        modelProfileId: _modelId,
      );
      final sources = await _readLinkedSources(_scope);
      final request = await _engine.prepareChat(
        conversationId: id,
        question: question,
        sources: sources,
        displayedTarget: displayed,
      );
      if (!mounted || !widget.active || chatRevision != _engine.chatRevision) {
        return;
      }
      final versions = sources.isEmpty
          ? const <String>{}
          : request.sourceVersions.all;
      _sourceCheck++;
      setState(() {
        _sourceVersions = versions;
        _chatCues = request.sourceVersions.chatCues(_runs);
        _displayedSourceVersion = sources.isEmpty
            ? null
            : request.sourceFingerprint;
      });
      if (sources.isNotEmpty &&
          reviewedSource != null &&
          !versions.contains(reviewedSource)) {
        throw AiFailure(l10n.aiHubTranscriptUpdated);
      }
      if (_scope.keys.any(
        (id) => !widget.recordings.any((r) => r.sessionId == id),
      )) {
        throw AiFailure(l10n.aiHubMissing);
      }
      FocusManager.instance.primaryFocus?.unfocus();
      _follow = true;
      final priorCount = _engine.document.runs.length;
      final submitted = _input.text;
      final clearInput =
          retryQuestion == null || submitted.trim() == question.trim();
      setState(() {
        _id = request.conversationId;
        if (clearInput) _input.clear();
      });
      try {
        await _engine.run(request, consent: true);
      } finally {
        if (mounted && _engine.document.runs.length == priorCount) {
          _id = id;
          if (clearInput) _input.text = submitted;
        }
      }
      if (_engine.document.runs.length == priorCount &&
          _engine.saveError != null) {
        throw AiFailure(_engine.saveError!);
      }
      if (mounted &&
          _engine.document.runs.length > priorCount &&
          _runs.isNotEmpty) {
        _serviceId = _current?.serviceId;
        _modelId = _current?.modelProfileId;
        if (clearInput &&
            _input.text.isEmpty &&
            _runs.last.status != AiRunStatus.complete) {
          _input.text = _current?.draft ?? '';
        }
      }
    } catch (e) {
      final message = _failure(e, l10n.aiChatFailedTryAgain);
      _showError(_model?.describeFailure(message) ?? message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _openHistory() async {
    await _edit(() async {
      _shell.currentState?.openDrawer();
    }, allowPending: true);
  }

  Future<void> _rename(AiConversation entry) async {
    final title = await showDialog<String>(
      context: context,
      builder: (_) => RenameConversationDialog(initial: entry.title),
    );
    if (title != null && mounted) {
      await _edit(() => _engine.renameConversation(entry.id, title));
    }
  }

  Future<void> _delete(AiConversation entry) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(l10n.deleteConversation),
        content: Text(
          '${entry.title}\n${l10n.thisDeletesQuestionsAndAnswersInThis}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.cancel),
          ),
          DialogDestructiveAction(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.delete353),
          ),
        ],
      ),
    );
    if (yes == true && mounted) {
      await _edit(() async {
        final pending = _draftAtCapacity;
        await _engine.deleteConversation(entry.id);
        if (!mounted) return;
        if (_id == entry.id) _select(null);
        if (pending) await _flushDraft();
      }, allowPending: true);
    }
  }

  Future<void> _share(AiConversation entry) async {
    final turns = _engine.document.runs.where(
      (r) => r.conversationId == entry.id,
    );
    if (turns.isEmpty) return;
    try {
      await widget.onShareText?.call(
        [
          entry.title,
          ...turns.map((r) => '${r.question}\n\n${r.text}'),
        ].join('\n\n'),
      );
    } catch (e) {
      _showError(_failure(e, l10n.aiChatFailedTryAgain));
    }
  }

  Future<void> _return() async {
    if (_exiting || _changing || widget.onReturnToRecord == null) return;
    _exiting = true;
    try {
      if (_sending || _engine.dirty) {
        final leave = await showDialog<bool>(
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
                onPressed: () => Navigator.pop(context),
                child: Text(l10n.stay),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l10n.leave),
              ),
            ],
          ),
        );
        if (!mounted || leave != true) return;
        if (_sending) _engine.cancel();
      } else if (_draftAtCapacity) {
        final copy = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text(l10n.leaveAiChat),
            content: Text(l10n.aiHubDraftLimit),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(l10n.stay),
              ),
              FilledButton(
                key: const Key('ai-copy-draft-and-leave'),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(l10n.aiHubCopyAndLeave),
              ),
            ],
          ),
        );
        if (!mounted || copy != true) return;
        await Clipboard.setData(ClipboardData(text: _input.text));
      } else {
        await _flushDraft();
      }
      if (!mounted) return;
      _engine.invalidatePreparedChat();
      setState(() => _allowExit = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onReturnToRecord?.call();
      });
    } catch (e) {
      _showError(_failure(e, l10n.aiHubSaveDraftFailed));
    } finally {
      _exiting = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    unawaited(_subscription?.cancel());
    _input.dispose();
    _scroll.dispose();
    if (widget.engine == null && _subscription != null) _engine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final runs = _runs, model = _model;
    final availableScope = [
      for (final r in widget.recordings)
        if (_scope.containsKey(r.sessionId)) r,
    ];
    final missingRecord = _scope.length != availableScope.length;
    final actionsEnabled = !_blocked;
    final drawer = _ChatHistory(
      chats: _engine.document.conversations,
      runs: _engine.document.runs,
      current: _id,
      onPick: (c) {
        _shell.currentState?.closeDrawer();
        unawaited(
          _edit(() async => _select(_engine.document.conversationById(c.id))),
        );
      },
      onNew: () {
        _shell.currentState?.closeDrawer();
        unawaited(startWithRecords([]));
      },
      onRename: _rename,
      onDelete: _delete,
      onShare: widget.onShareText == null ? null : _share,
    );
    final historyButton = IconButton(
      key: const Key('ai-hub-history'),
      tooltip: strings.chatHistory,
      onPressed: actionsEnabled ? _openHistory : null,
      icon: const Icon(Icons.menu_rounded),
    );
    final fromRecord = widget.onReturnToRecord != null;
    final scaffold = Scaffold(
      key: _shell,
      drawer: drawer,
      drawerEnableOpenDragGesture: actionsEnabled,
      onDrawerChanged: (open) {
        if (open) {
          FocusManager.instance.primaryFocus?.unfocus();
          _persistInBackground();
        }
      },
      backgroundColor: context.productColors.surface,
      appBar: AppBar(
        centerTitle: true,
        title: Text(fromRecord ? strings.aiHubRecordChat : 'MomentAI'),
        leading: fromRecord
            ? IconButton(
                tooltip: strings.aiHubBackToRecording,
                icon: const Icon(Icons.arrow_back_ios_new_rounded),
                onPressed: _changing ? null : _return,
              )
            : historyButton,
        actions: [
          if (fromRecord) historyButton,
          IconButton(
            key: const Key('ai-hub-new'),
            tooltip: strings.newConversation,
            onPressed: actionsEnabled ? () => startWithRecords([]) : null,
            icon: const Icon(Icons.note_add_outlined),
          ),
        ],
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1),
        ),
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, box) {
            final compact = box.maxHeight < 350;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: GestureDetector(
                    excludeFromSemantics: true,
                    behavior: HitTestBehavior.opaque,
                    onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                    child: runs.isEmpty
                        ? Center(
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (!compact)
                                    Icon(
                                      Icons.auto_awesome_outlined,
                                      color: context.productColors.primary,
                                      size: 32,
                                    ),
                                  const SizedBox(height: 10),
                                  Text(
                                    _scope.isEmpty
                                        ? strings.aiHubGreeting
                                        : strings.aiHubScopedGreeting,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleMedium,
                                  ),
                                ],
                              ),
                            ),
                          )
                        : NotificationListener<ScrollNotification>(
                            onNotification: (n) {
                              if ((n is ScrollUpdateNotification &&
                                      n.dragDetails != null) ||
                                  (n is UserScrollNotification &&
                                      n.direction != ScrollDirection.idle) ||
                                  n is ScrollEndNotification) {
                                _follow = n.metrics.extentAfter < 60;
                              }
                              return false;
                            },
                            child: ListView.builder(
                              key: const Key('ai-hub-messages'),
                              controller: _scroll,
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                              itemCount: runs.length,
                              itemBuilder: (ctx, i) {
                                final run = runs[i];
                                bool changed(AiRun answer) =>
                                    answer.status == AiRunStatus.complete &&
                                    !missingRecord &&
                                    _sourceVersions.isNotEmpty &&
                                    _storedDigest.hasMatch(
                                      answer.sourceFingerprint,
                                    ) &&
                                    !_sourceVersions.contains(
                                      answer.sourceFingerprint,
                                    );
                                return AiChatTurn(
                                  key: ValueKey(run.id),
                                  run: run,
                                  onSwitchModel: !actionsEnabled
                                      ? null
                                      : () {
                                          final menu = _modelMenu.currentState;
                                          if (menu == null) {
                                            _configureService();
                                          } else {
                                            menu.showButtonMenu();
                                          }
                                        },
                                  onRetry:
                                      model?.canRetry(_current, run) == true
                                      ? () => _send(
                                          model,
                                          retryQuestion: run.question,
                                        )
                                      : null,
                                  sourceChanged: changed(run),
                                  repeatedChange: i > 0 && changed(runs[i - 1]),
                                  sources: widget.onOpenRecord == null
                                      ? null
                                      : AiAnswerSources(
                                          run: run,
                                          cues: _chatCues,
                                          legacyRecords:
                                              _current?.records ?? const {},
                                          currentTitle: (id) {
                                            final record = _linkedRecord(id);
                                            return record == null
                                                ? null
                                                : _recordName(record);
                                          },
                                          onOpen: _openAnswerSource,
                                        ),
                                );
                              },
                            ),
                          ),
                  ),
                ),
                if (_engine.loadError != null ||
                    _engine.dirty ||
                    _error != null ||
                    (missingRecord && _scope.length > 1))
                  _FailureLine(
                    message:
                        _error ??
                        _engine.loadError ??
                        _engine.saveError ??
                        (missingRecord
                            ? strings.aiHubMissing
                            : strings.aiHubSaveDraftFailed),
                    onRetry: _engine.dirty
                        ? () async {
                            await _engine.retrySave();
                            if (mounted) setState(() => _error = null);
                          }
                        : !_engine.loaded
                        ? _load
                        : null,
                  ),
                _Composer(
                  modelMenuKey: _modelMenu,
                  input: _input,
                  conversation: _id,
                  active: widget.active && !_changing,
                  onVoiceError: _showError,
                  compact: compact,
                  model: model,
                  options: aiChatModelOptions(_engine.catalog),
                  selected: (_serviceId, _modelId),
                  records: {
                    for (final id in _scope.keys)
                      id: switch (_linkedRecord(id)) {
                        final record? => _recordName(record),
                        null => strings.aiHubMissing,
                      },
                  },
                  onRemove: (id) => _setScope({..._scope}..remove(id)),
                  enabled: actionsEnabled,
                  sending: _sending,
                  canStop: _runs.any((r) => r.status == AiRunStatus.running),
                  onEdit: _edited,
                  onSend: () => _send(model),
                  onStop: _engine.cancel,
                  onPickScope: _pickScope,
                  onConfigure: _configureService,
                  onPickModel: _pickChatModel,
                ),
              ],
            );
          },
        ),
      ),
    );
    if (widget.onReturnToRecord == null) return scaffold;
    return PopScope<void>(
      canPop: _allowExit,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_return());
      },
      child: scaffold,
    );
  }
}
