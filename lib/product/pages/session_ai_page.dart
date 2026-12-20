import 'dart:async';

import 'package:flutter/material.dart';
// ignore_for_file: prefer_initializing_formals
import 'package:momentai/l10n/app_localization.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_ports.dart';
import '../../core/ai/ai_request.dart';
import '../../core/ai/ai_session_engine.dart';
import '../ai_services.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../recording_summary_text.dart';
import '../session_ai_source.dart';
import '../widgets/ai_answer_sources.dart';
import '../widgets/ai_markdown_view.dart';
import '../widgets/dialog_destructive_action.dart';
import '../widgets/record_gap_notice.dart';
import '../widgets/rename_conversation_dialog.dart';
import 'ai_settings_page.dart';

class SessionAiSummaryPane extends StatefulWidget {
  const SessionAiSummaryPane({
    super.key,
    required this.sessionId,
    required this.services,
    required this.store,
    this.engine,
    required this.loadSource,
    this.onBusyChanged,
    this.sourceVersion,
    this.recordingStartedAt,
  });
  final String sessionId;
  final AiServices services;
  final AiDocumentStore store;

  /// Owned by the record page when summary and chat share a workspace.
  final AiSessionEngine? engine;
  final Future<AiSourceSnapshot> Function() loadSource;
  final ValueChanged<bool>? onBusyChanged;
  final Object? sourceVersion;
  final DateTime? recordingStartedAt;

  @override
  State<SessionAiSummaryPane> createState() => _SessionAiSummaryPaneState();
}

class _SessionAiSummaryPaneState extends State<SessionAiSummaryPane> {
  late final AiSessionEngine _engine;
  StreamSubscription<void>? _subscription;
  AiSourceSnapshot? _source;
  Set<String> _displayVersions = const {};
  Set<String>? _originalTitleVersions;

  bool _matchesGeneratedTitle(AiRun run) {
    final source = _source;
    final startedAt = widget.recordingStartedAt;
    if (source == null ||
        startedAt == null ||
        RecordingSummaryText.tryParse(run.text)?.suggestedTitle !=
            source.title) {
      return false;
    }
    // A saved summary may itself have replaced the localized date title.
    // This exception applies only to that summary, never to chat history.
    final versions = _originalTitleVersions ??= _defaultTitleVersions(
      source,
      startedAt,
    );
    return versions.contains(run.sourceFingerprint);
  }

  Set<String> _defaultTitleVersions(
    AiSourceSnapshot source,
    DateTime startedAt,
  ) {
    final versions = <String>{};
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = lookupAppLocalizations(locale);
      final input = source.withTitle(
        defaultSessionTitle(startedAt, strings: strings),
      );
      versions.add(input.fingerprint);
      final previous = input.legacyFingerprint(strings);
      if (previous != null) versions.add(previous);
    }
    return versions;
  }

  void _setSource(AiSourceSnapshot? source) {
    _source = source;
    _originalTitleVersions = null;
    _displayVersions = source == null
        ? const {}
        : displayVersionsForAiSources([source]);
  }

  AiChatModelOption? _pickedModel;
  AiChatModelOption? get _selectedModel => AiChatModelOption.selected(
    _engine.catalog,
    AiRunKind.summary,
    serviceId: _pickedModel?.serviceId,
    modelProfileId: _pickedModel?.model.id,
  );
  var _preparing = false;
  bool _reviewingAgain = false;
  String? _error;
  int _sourceRefresh = 0;

  @override
  void didUpdateWidget(covariant SessionAiSummaryPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recordingStartedAt != widget.recordingStartedAt) {
      _originalTitleVersions = null;
    }
    if (oldWidget.sourceVersion != widget.sourceVersion) {
      unawaited(_refreshSource());
    }
  }

  Future<void> _refreshSource() async {
    final revision = ++_sourceRefresh;
    try {
      final source = await widget.loadSource();
      if (mounted && revision == _sourceRefresh) {
        setState(() {
          if (_source == null) _error = null;
          _setSource(source);
        });
      }
    } catch (error) {
      if (mounted && revision == _sourceRefresh) {
        setState(() {
          _setSource(null);
          _error = l10n.couldNotReadTheRecordingSourceTry;
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _engine =
        widget.engine ??
        widget.services.createDetailEngine(widget.sessionId, widget.store);
    _subscription = _engine.changes.listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    final revision = ++_sourceRefresh;
    await _engine.ensureLoaded();
    try {
      final source = await widget.loadSource();
      if (!mounted) return;
      setState(() {
        if (revision == _sourceRefresh) {
          _setSource(source);
          _error = null;
        }
      });
    } catch (error) {
      if (mounted && revision == _sourceRefresh) {
        setState(
          () => _error = error is AiFailure
              ? error.message
              : l10n.couldNotReadTheRecordingTextTry,
        );
      }
    }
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
      if (!mounted) return;
      setState(() => _error = l10n.couldNotReadModelServiceSettingsTry);
    }
  }

  Future<void> _generate(
    AiSourceSnapshot displayedSource,
    AiChatModelOption displayedModel,
  ) async {
    if (_preparing || _engine.busy || _engine.dirty) return;
    setState(() {
      _preparing = true;
      _error = null;
    });
    _reportBusy(true);
    try {
      final source = await widget.loadSource();
      if (!mounted) return;
      if (source.text.trim().isEmpty) {
        setState(() {
          _setSource(source);
          _error = l10n.summaryReviewChanged;
        });
        return;
      }
      final request = await _engine.prepare(
        source,
        AiRunKind.summary,
        serviceId: _pickedModel != null ? displayedModel.serviceId : null,
        modelProfileId: _pickedModel != null ? displayedModel.model.id : null,
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      final target = displayedModel.configuration;
      if (!_engine.matchesSummaryPreview(request, displayedSource, target)) {
        setState(() {
          _setSource(source);
          _error = l10n.summaryReviewChanged;
        });
        return;
      }
      await _engine.run(request, consent: true);
      if (mounted && !_engine.dirty && _engine.saveError == null) {
        setState(() => _reviewingAgain = false);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is AiFailure
              ? error.message
              : l10n.aiSummaryFailedTryAgain;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _preparing = false);
        _reportBusy(false);
      }
    }
  }

  void _reportBusy(bool value) {
    final callback = widget.onBusyChanged;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted || !value) callback(value);
    });
  }

  Future<void> _showSummarySource() async {
    if (_engine.busy || _preparing) return;
    final choices = aiChatModelOptions(_engine.catalog);
    if (choices.isEmpty) {
      await _openSettings();
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
        children: [
          ListTile(
            title: Text(
              l10n.summaryModelMissing,
              style: Theme.of(sheetContext).textTheme.titleMedium,
            ),
          ),
          for (final choice in choices)
            ListTile(
              key: ValueKey('summary-choice-${choice.model.id}'),
              title: Text(choice.model.name),
              subtitle: Text('${choice.serviceName} · ${choice.model.modelId}'),
              trailing: choice == _selectedModel
                  ? const Icon(Icons.check)
                  : null,
              onTap: () {
                setState(() {
                  _pickedModel = choice;
                  _error = null;
                });
                Navigator.pop(sheetContext);
              },
            ),
          ListTile(
            key: const Key('ai-open-settings'),
            leading: const Icon(Icons.tune_rounded),
            title: Text(l10n.manageModelServices),
            onTap: () {
              Navigator.pop(sheetContext);
              unawaited(_openSettings());
            },
          ),
        ],
      ),
    );
  }

  Future<void> _clear() async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.deleteThisRecordingSAiSummary),
        content: Text(l10n.onlyAiGeneratedContentWillBeDeleted),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          DialogDestructiveAction(
            key: const Key('ai-confirm-clear'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.delete353),
          ),
        ],
      ),
    );
    if (approved == true && mounted) await _engine.clear(AiRunKind.summary);
  }

  @override
  void dispose() {
    _reportBusy(false);
    unawaited(_subscription?.cancel());
    if (widget.engine == null) _engine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final summaries = _engine.document.runs
        .where((run) => run.kind == AiRunKind.summary)
        .toList()
        .reversed
        .toList();
    final latest = summaries.firstOrNull;
    final saved = summaries
        .where((run) => run.status == AiRunStatus.complete)
        .firstOrNull;
    final source = _source, model = _selectedModel;
    final showReview = saved == null || _reviewingAgain;
    final blocked =
        !_engine.loaded || _engine.busy || _preparing || _engine.dirty;
    return Column(
      key: const Key('session-ai-summary-pane'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (summaries.isNotEmpty) ...[
          Row(
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                size: 15,
                color: context.productColors.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.aiSummary,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: l10n.summaryActions,
                icon: const Icon(Icons.more_horiz_rounded, size: 20),
                enabled: !blocked,
                onSelected: (value) => value == 'regenerate'
                    ? setState(() => _reviewingAgain = true)
                    : unawaited(_clear()),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'regenerate',
                    child: Text(l10n.regenerate),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(l10n.deleteSummary),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        if (_engine.loadError != null || _error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              _error ?? _engine.loadError!,
              key: const Key('ai-error'),
              style: TextStyle(color: context.productColors.error),
            ),
          ),
        if (!_engine.busy &&
            (_source == null && _error != null || _engine.loadError != null))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(onPressed: _load, child: Text(l10n.retry)),
          ),
        if (_engine.saveError != null) ...[
          const SizedBox(height: 8),
          Text(
            _engine.saveError!,
            style: TextStyle(color: context.productColors.error),
          ),
          if (_engine.dirty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('ai-retry-save'),
                onPressed: _engine.retrySave,
                child: Text(l10n.retrySavingNoModelCall),
              ),
            ),
        ],
        const SizedBox(height: 4),
        if (showReview && !_engine.busy && !_engine.dirty && source != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.summarySendTo,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  ListTile(
                    key: const Key('ai-summary-model-picker'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      model == null
                          ? l10n.summaryModelMissing
                          : '${model.serviceName} · ${model.model.name}',
                    ),
                    subtitle:
                        model != null && model.model.name != model.model.modelId
                        ? Text(
                            model.model.modelId,
                            style: Theme.of(context).textTheme.bodyMedium,
                          )
                        : null,
                    horizontalTitleGap: 4,
                    minVerticalPadding: 4,
                    titleTextStyle: Theme.of(context).textTheme.titleSmall,
                    trailing: const Icon(Icons.expand_more_rounded, size: 20),
                    onTap: blocked ? null : _showSummarySource,
                  ),
                  if (model != null)
                    Text(
                      model.service.endpoint.toString(),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  const Divider(height: 20),
                  const SizedBox(height: 2),
                  Text(
                    l10n.summarySendContent,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.summaryScope(
                      source.title,
                      localizedTextLayer(source.textLayer) ?? source.textLayer,
                    ),
                  ),
                  if (source.speakerText != null)
                    Text(l10n.aiHubSpeakerPayload),
                  if (source.hasGaps)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        l10n.theRecordingHasConfirmedGapsAiCannot,
                        key: const Key('ai-gap-warning'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.summaryLocalMedia,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 14),
                  if (source.text.trim().isEmpty)
                    Text(l10n.thisRecordingHasNoUsableTextFor)
                  else if (model != null)
                    FilledButton.icon(
                      key: const Key('ai-generate'),
                      onPressed: blocked
                          ? null
                          : () => _generate(source, model),
                      icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                      label: Text(
                        _reviewingAgain ? l10n.regenerate : l10n.aiSummary,
                      ),
                    ),
                  if (_reviewingAgain && saved != null)
                    TextButton(
                      onPressed: blocked
                          ? null
                          : () => setState(() => _reviewingAgain = false),
                      child: Text(l10n.cancel),
                    ),
                ],
              ),
            ),
          ),
        if (!showReview && saved.hasGaps)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              l10n.theRecordingHasConfirmedGapsAiCannot,
              key: const Key('ai-gap-warning'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (latest != null && latest != saved)
          _SummaryRunView(run: latest, sourceChanged: false),
        if (saved != null && saved != latest)
          const SizedBox(height: ProductMetrics.itemGap),
        if (saved != null)
          _SummaryRunView(
            run: saved,
            sourceChanged:
                _displayVersions.isNotEmpty &&
                !_displayVersions.contains(saved.sourceFingerprint) &&
                !_matchesGeneratedTitle(saved),
          ),
        if (_preparing || _engine.busy)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(),
          ),
        if (_engine.busy) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton(
              key: const Key('ai-stop'),
              onPressed: _engine.cancel,
              child: Text(l10n.stopGenerating),
            ),
          ),
        ],
      ],
    );
  }
}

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
    String? recordTitle,
  }) : _recordTitle = recordTitle;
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
  AiSourceSnapshot? _source;
  AiSourceVersions? _sourceVersions;
  // Retain the requested IDs even if the service temporarily disappears.
  // A missing explicit choice must never become the current default.
  AiChatModelOption? get _selectedModel => AiChatModelOption.selected(
    _engine.catalog,
    AiRunKind.chat,
    serviceId: _currentChat?.serviceId,
    modelProfileId: _currentChat?.modelProfileId,
  );
  String? _conversationId;
  AiConversation? get _currentChat => _engine.document.conversations
      .where((c) => c.id == _conversationId)
      .firstOrNull;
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

  Future<void> _load() async {
    await _engine.ensureLoaded();
    try {
      final source = await widget.loadSource();
      if (!_engine.loaded) throw AiFailure(l10n.aiHistoryIsNotReady);
      var conversations = _engine.document.conversations;
      if (conversations.isEmpty) {
        _conversationId = await _engine.createConversation();
      } else {
        conversations = [...conversations]
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        _conversationId = conversations.first.id;
      }
      if (!mounted) return;
      setState(() {
        _source = source;
        _sourceVersions = AiSourceVersions([source]);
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
          !needsConsent ||
          await showModalBottomSheet<bool>(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.transparent,
                builder: (_) => AiConsentSheet(request: request),
              ) ==
              true;
      if (!approved || !mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() {
        _conversationId = request.conversationId;
        _source = source;
        _sourceVersions = request.sourceVersions;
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
      final remaining = [..._engine.document.conversations]
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      target = remaining.isEmpty
          ? await _engine.createConversation()
          : remaining.first.id;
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
    final runs = _engine.document.runs
        .where(
          (run) =>
              run.kind == AiRunKind.chat &&
              run.conversationId == _conversationId,
        )
        .toList();
    final chat = _currentChat;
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
            catalog: _engine.catalog,
            selected: _selectedModel,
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
                          (widget.recordTitle.isEmpty
                                  ? l10n.untitledRecording
                                  : widget.recordTitle)
                              .toString(),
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
                              _formatChatDate(runs.first.createdAt),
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
                            onRetry: _selectedModel?.canRetry(chat, run) == true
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

class AiConversationHistoryPage extends StatefulWidget {
  const AiConversationHistoryPage({
    super.key,
    required this.engine,
    required this.selectedId,
    String? recordTitle,
  }) : _recordTitle = recordTitle;
  final AiSessionEngine engine;
  final String? selectedId;
  final String? _recordTitle;
  String get recordTitle => _recordTitle ?? l10n.currentRecording;
  @override
  State<AiConversationHistoryPage> createState() =>
      _AiConversationHistoryPageState();
}

class _AiConversationHistoryPageState extends State<AiConversationHistoryPage> {
  String? _error;
  final _search = TextEditingController();
  var _query = '';

  Future<void> _createConversation() async {
    try {
      final id = await widget.engine.createConversation();
      if (mounted) Navigator.pop(context, id);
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

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _rename(AiConversation conversation) async {
    final title = await showDialog<String>(
      context: context,
      builder: (_) => RenameConversationDialog(initial: conversation.title),
    );
    if (title == null || !mounted) return;
    try {
      await widget.engine.renameConversation(conversation.id, title);
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = error is AiFailure ? error.message : l10n.couldNotRename,
        );
      }
    }
  }

  Future<void> _delete(AiConversation conversation) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.delete((conversation.title).toString())),
        content: Text(l10n.thisDeletesQuestionsAndAnswersInThis),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          DialogDestructiveAction(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.delete353),
          ),
        ],
      ),
    );
    if (approved == true && mounted) {
      await widget.engine.deleteConversation(conversation.id);
      setState(() {});
    }
  }

  Future<void> _showActions(AiConversation conversation) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(l10n.renameConversation),
                onTap: () => Navigator.pop(context, 'rename'),
              ),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: context.productColors.error,
                ),
                title: Text(
                  l10n.deleteConversation,
                  style: TextStyle(color: context.productColors.error),
                ),
                onTap: () => Navigator.pop(context, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      await _rename(conversation);
    } else if (action == 'delete') {
      await _delete(conversation);
    }
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final conversations = [...widget.engine.document.conversations]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final normalized = _query.trim().toLowerCase();
    final filtered = normalized.isEmpty
        ? conversations
        : conversations
              .where(
                (conversation) =>
                    conversation.title.toLowerCase().contains(normalized),
              )
              .toList(growable: false);
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text(l10n.chatHistory),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1),
        ),
        actions: [
          IconButton(
            key: const Key('ai-history-new-chat'),
            tooltip: l10n.newConversation393,
            onPressed: _createConversation,
            icon: const Icon(Icons.add_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
          children: [
            TextField(
              key: const Key('ai-history-search'),
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                hintText: l10n.searchQuestionsOrRecordings,
                prefixIcon: Icon(Icons.search_rounded, size: 20),
                isDense: true,
                filled: true,
                fillColor: context.productColors.surfaceContainerLow,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(13)),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(13)),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 22),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: context.productColors.error),
              ),
            if (filtered.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.recent,
                      style: TextStyle(
                        fontSize: 13,
                        color: context.productColors.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    l10n.conversations((filtered.length).toString()),
                    style: TextStyle(
                      fontSize: 12,
                      color: context.productColors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            Material(
              color: Colors.transparent,
              child: Column(
                children: [
                  for (var index = 0; index < filtered.length; index++) ...[
                    ListTile(
                      key: Key('ai-conversation-${filtered[index].id}'),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 2),
                      leading: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: context.productColors.primaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 19,
                          color: context.productColors.primary,
                        ),
                      ),
                      title: Text(
                        filtered[index].title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        widget.recordTitle.isEmpty
                            ? l10n.untitledRecording
                            : widget.recordTitle,
                      ),
                      onTap: () => Navigator.pop(context, filtered[index].id),
                      onLongPress: () => _showActions(filtered[index]),
                      trailing: _ConversationMeta(
                        time: _formatConversationTime(
                          filtered[index].updatedAt,
                        ),
                        selected: filtered[index].id == widget.selectedId,
                      ),
                    ),
                    if (index != filtered.length - 1)
                      const Divider(height: 1, indent: 72),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConversationMeta extends StatelessWidget {
  const _ConversationMeta({required this.time, required this.selected});

  final String time;
  final bool selected;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 42,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          time,
          style: TextStyle(
            color: context.productColors.onSurfaceVariant,
            fontSize: 12,
          ),
        ),
        if (selected)
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: context.productColors.primary,
              shape: BoxShape.circle,
            ),
          ),
      ],
    ),
  );
}

class AiConsentSheet extends StatelessWidget {
  const AiConsentSheet({super.key, required this.request});
  final AiPreparedRequest request;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final config = request.configuration;
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.all(10),
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
        height: MediaQuery.sizeOf(context).height * 0.68,
        decoration: BoxDecoration(
          color: context.productColors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: context.productColors.primaryContainer,
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Icon(
                          Icons.verified_user_outlined,
                          color: context.productColors.primary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      l10n.useYourModelService,
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      l10n.aiFeaturesSendTheCurrentRecordingS,
                      style: TextStyle(
                        color: context.productColors.onSurfaceVariant,
                        height: 1.6,
                      ),
                    ),
                    const SizedBox(height: 15),
                    Container(
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: context.productColors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        children: [
                          _ConsentFact(
                            l10n.onlyThisRecordingSTextSpeakerLabels,
                          ),
                          SizedBox(height: 9),
                          _ConsentFact(l10n.audioImagesNotesAndApiKeysAre),
                          SizedBox(height: 9),
                          _ConsentFact(l10n.shownOnceBeforeFirstUsingAi),
                        ],
                      ),
                    ),
                    const SizedBox(height: 13),
                    Text(
                      '${config.modelName}  ·  ${config.endpoint}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.productColors.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const Key('ai-confirm-send'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.agreeAndContinue),
            ),
            const SizedBox(height: 4),
            TextButton(
              key: const Key('ai-cancel-consent'),
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.notNow),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConsentFact extends StatelessWidget {
  const _ConsentFact(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(Icons.check_rounded, size: 16, color: context.productColors.primary),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            color: context.productColors.onSurfaceVariant,
            fontSize: 12,
            height: 1.45,
          ),
        ),
      ),
    ],
  );
}

class _AiModelMenu extends StatelessWidget {
  const _AiModelMenu({
    required this.catalog,
    required this.selected,
    required this.enabled,
    required this.onChanged,
    required this.onNewChat,
    required this.onOpenSettings,
  });

  final AiModelCatalog catalog;
  final AiChatModelOption? selected;
  final bool enabled;
  final ValueChanged<AiChatModelOption> onChanged;
  final VoidCallback onNewChat;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final options = aiChatModelOptions(catalog);
    if (options.isEmpty) {
      return Text(l10n.aiChat);
    }
    final value = options.where((item) => item == selected).firstOrNull;
    return PopupMenuButton<Object>(
      key: const Key('ai-chat-model-menu'),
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
                  child: Text(
                    '${option.serviceName} · ${option.model.name}',
                    overflow: TextOverflow.ellipsis,
                  ),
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

class _SummaryRunView extends StatelessWidget {
  const _SummaryRunView({required this.run, required this.sourceChanged});

  final AiRun run;
  final bool sourceChanged;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final document = RecordingSummaryText.tryParse(run.text);
    if (document == null || run.status != AiRunStatus.complete) {
      return _AiRunCard(run: run, sourceChanged: sourceChanged);
    }
    return Column(
      key: const Key('ai-summary-structured'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sourceChanged)
          Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              l10n.theRecordingTextOrSpeakersHaveChanged,
              style: TextStyle(color: context.productColors.tertiary),
            ),
          ),
        Container(
          padding: const EdgeInsets.all(ProductMetrics.gutter),
          decoration: BoxDecoration(
            color: context.productColors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(ProductMetrics.groupRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                document.suggestedTitle.isEmpty
                    ? l10n.keyTakeaway
                    : l10n.aiSuggestedRecordingTitle,
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 9),
              SelectableText(
                document.suggestedTitle.isEmpty
                    ? document.headline
                    : document.suggestedTitle,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (document.suggestedTitle.isNotEmpty) Text(document.headline),
              if (document.overview.isNotEmpty) ...[
                const SizedBox(height: 9),
                AiMarkdownView(data: document.overview, compact: true),
              ],
              const SizedBox(height: 15),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _SummaryTag(
                    l10n.keyPoints((document.keyPointCount).toString()),
                  ),
                  _SummaryTag(
                    l10n.conclusions((document.conclusionCount).toString()),
                  ),
                  _SummaryTag(
                    run.hasGaps ? l10n.contentHasGaps : l10n.noContentGaps,
                  ),
                ],
              ),
            ],
          ),
        ),
        _SummarySection(title: l10n.keyPoints419, markdown: document.keyPoints),
        _SummarySection(
          title: l10n.conclusions420,
          markdown: document.conclusions,
        ),
        const SizedBox(height: 18),
        const Divider(height: 1),
        const SizedBox(height: 12),
        Row(
          children: [
            Icon(
              Icons.smart_toy_outlined,
              size: 14,
              color: context.productColors.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                run.model,
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
            ),
            Flexible(
              child: Text(
                l10n.updated(
                  (_formatConversationTime(run.createdAt)).toString(),
                ),
                textAlign: TextAlign.end,
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SummaryTag extends StatelessWidget {
  const _SummaryTag(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: context.productColors.surface,
      borderRadius: BorderRadius.circular(ProductMetrics.badgeRadius),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: context.productColors.onSurfaceVariant,
        fontSize: 12,
      ),
    ),
  );
}

class _SummarySection extends StatelessWidget {
  const _SummarySection({required this.title, required this.markdown});

  final String title;
  final String markdown;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 22, 2, 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: context.productSectionTitle),
        const SizedBox(height: 10),
        AiMarkdownView(data: markdown, compact: true),
      ],
    ),
  );
}

class _AiRunCard extends StatelessWidget {
  const _AiRunCard({required this.run, required this.sourceChanged});
  final AiRun run;
  final bool sourceChanged;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Container(
      key: Key('ai-run-${run.id}'),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
      decoration: BoxDecoration(
        color: context.productColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: context.productColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (sourceChanged)
            Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text(
                l10n.theRecordingTextOrSpeakersHaveChanged,
                style: TextStyle(color: context.productColors.tertiary),
              ),
            ),
          if (run.text.isNotEmpty) ...[AiMarkdownView(data: run.text)],
          if (run.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                run.error!,
                style: TextStyle(color: context.productColors.error),
              ),
            ),
          const SizedBox(height: 18),
          const Divider(height: 1),
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(
                Icons.smart_toy_outlined,
                size: 14,
                color: context.productColors.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${run.model} · ${_runStatus(run.status)}',
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ),
              if (run.totalTokens != null)
                Text(
                  '${run.totalTokens} tokens',
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class AiChatTurn extends StatelessWidget {
  const AiChatTurn({
    super.key,
    required this.run,
    required this.onRetry,
    this.sourceChanged = false,
    this.sources,
  });
  final Widget? sources;
  final bool sourceChanged;
  final AiRun run;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Padding(
      padding: const EdgeInsets.only(bottom: ProductMetrics.groupGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 310),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: context.productColors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(ProductMetrics.groupRadius),
              ),
              child: SelectableText(
                run.question,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
          ),
          const SizedBox(height: ProductMetrics.gutter),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (sourceChanged) ...[
                Text(
                  l10n.theRecordingTextOrSpeakersHaveChanged423,
                  style: TextStyle(
                    color: context.productColors.tertiary,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 4),
              ],
              if (run.status != AiRunStatus.complete)
                Text(
                  '${run.model} · ${_runStatus(run.status)}',
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              if (run.text.isNotEmpty) ...[
                if (run.status != AiRunStatus.complete)
                  const SizedBox(height: 8),
                AiMarkdownView(data: run.text),
                ?sources,
              ],
              if (run.error != null) ...[
                const SizedBox(height: 8),
                Text(
                  run.error!,
                  style: TextStyle(color: context.productColors.error),
                ),
                if (onRetry != null)
                  TextButton(onPressed: onRetry, child: Text(l10n.sendAgain)),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class AiChatModelOption {
  const AiChatModelOption(this.service, this.model);

  static AiChatModelOption? selected(
    AiModelCatalog catalog,
    AiRunKind kind, {
    String? serviceId,
    String? modelProfileId,
  }) {
    final option = catalog.findTextModel(
      kind,
      serviceId: serviceId,
      modelProfileId: modelProfileId,
    );
    return option == null
        ? null
        : AiChatModelOption(option.service, option.model);
  }

  final AiServiceProfile service;
  final AiModelProfile model;
  String get serviceId => service.id;
  String get serviceName => service.name;
  AiConfiguration get configuration =>
      AiConfiguration.fromProfiles(service, model);

  String describeFailure(String message) {
    if (message != l10n.chatTargetChanged) return message;
    final host = Uri.parse(service.baseUrl).host;
    return '$message\n$serviceName · ${model.name} · $host';
  }

  bool canRetry(AiConversation? chat, AiRun run) {
    if (run.error == null || chat == null) return false;
    try {
      return chat.canRetry(run, configuration);
    } on AiFailure {
      // Keep local answers readable if the saved configuration is unusable.
      return false;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is AiChatModelOption &&
      other.serviceId == serviceId &&
      other.model.id == model.id;

  @override
  int get hashCode => Object.hash(serviceId, model.id);
}

List<AiChatModelOption> aiChatModelOptions(AiModelCatalog catalog) => [
  for (final service in catalog.services)
    for (final model in service.textModels) AiChatModelOption(service, model),
];

String _runStatus(AiRunStatus status) => switch (status) {
  AiRunStatus.running => l10n.generating,
  AiRunStatus.complete => l10n.completed,
  AiRunStatus.failed => l10n.failed,
  AiRunStatus.interrupted => l10n.interrupted428,
};

String _formatConversationTime(DateTime value) {
  final local = value.toLocal();
  final now = DateTime.now();
  final difference = now.difference(local);
  if (!difference.isNegative && difference.inMinutes < 1) return l10n.justNow;
  if (!difference.isNegative && difference.inMinutes < 60) {
    return l10n.minAgo((difference.inMinutes).toString());
  }
  if (_sameDay(local, now)) {
    return '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }
  final yesterday = now.subtract(const Duration(days: 1));
  if (_sameDay(local, yesterday)) return l10n.yesterday;
  return formatSessionDate(local);
}

String _formatChatDate(DateTime value) {
  final local = value.toLocal();
  final now = DateTime.now();
  final time =
      '${local.hour.toString().padLeft(2, '0')}:'
      '${local.minute.toString().padLeft(2, '0')}';
  if (_sameDay(local, now)) return l10n.today((time).toString());
  final yesterday = now.subtract(const Duration(days: 1));
  if (_sameDay(local, yesterday)) return l10n.yesterday434((time).toString());
  return formatSessionDate(local);
}

bool _sameDay(DateTime left, DateTime right) =>
    left.year == right.year &&
    left.month == right.month &&
    left.day == right.day;
