import 'dart:async';

import 'package:momentai/l10n/app_localization.dart';

import 'ai_models.dart';
import 'ai_ports.dart';
import 'ai_presets.dart';
import 'ai_provider.dart';
import 'ai_request.dart';
import 'summary_quality.dart';

/// Platform-neutral state machine; no recording gateway or widget dependency.
class AiSessionEngine {
  AiSessionEngine({
    required this.sessionId,
    required this.provider,
    required this._credentialStore,
    required this.documentStore,
  }) : _workspace = false,
       document = AiDocument(sessionId, const []);

  AiSessionEngine.chat({
    required this.provider,
    required this._credentialStore,
    required this.documentStore,
  }) : sessionId = chatWorkspaceId,
       _workspace = true,
       document = AiDocument(chatWorkspaceId, const []);

  static const chatWorkspaceId = aiChatWorkspaceId;
  // Transient activity only. A persisted running intent without a live owner
  // belongs to a previous process, just like history restored after a restart.
  static final _active = <String>{};
  static final _activity = StreamController<void>.broadcast();
  static Stream<void> get activityChanges => _activity.stream;
  static bool isGenerating(String runId) => _active.contains(runId);
  final bool _workspace;
  AiPreparedRequest? _preparedChat;
  ({AiPreparedRequest request, bool followsDefault})? _preparedSummary;
  int _chatRevision = 0;
  Future<void> _pendingDraft = Future<void>.value();

  final String sessionId;
  final AiProvider provider;
  final AiCredentialStore _credentialStore;
  final AiDocumentStore documentStore;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  AiDocument document;
  late AiDocument _lastStored;
  AiModelCatalog catalog = AiModelCatalog.empty();
  bool loaded = false;
  bool busy = false;
  bool dirty = false;
  String? loadError;
  String? saveError;
  AiCancellation? _cancellation;
  SummaryInvocation? _pendingMetrics;
  bool _disposed = false;
  Future<void>? _initialLoad;

  /// Loading a document, retrying a save and running chat also set [busy].
  /// Only offer to stop a summary owned by this engine.
  AiRun? get runningSummary {
    final last = document.runs.lastOrNull;
    if (_cancellation == null ||
        last == null ||
        last.kind != AiRunKind.summary ||
        last.status != AiRunStatus.running) {
      return null;
    }
    return last;
  }

  /// Both views join the first read; mounting a view must not replace live state.
  Future<void> ensureLoaded() {
    if (loaded) return Future<void>.value();
    return _initialLoad ??= load().whenComplete(() => _initialLoad = null);
  }

  void _notify() {
    if (!_disposed) _changes.add(null);
  }

  Future<void> load() async {
    if (busy || _disposed) return;
    busy = true;
    loaded = false;
    _preparedSummary = null;
    invalidatePreparedChat();
    loadError = null;
    _notify();
    try {
      final values = await Future.wait<Object>([
        documentStore.read(sessionId),
        _credentialStore.readModels(),
      ]);
      final value = values[0] as AiDocument;
      catalog = values[1] as AiModelCatalog;
      _adoptStoredDocument(value);
      if (!_workspace &&
          !catalog.hasRemoteProcessingConsent &&
          document.consentGrants.any((grant) => grant.scopeVersion == 1)) {
        try {
          catalog = await _grantConsent();
        } catch (_) {
          // Safe fallback: show the one-time sheet again rather than assuming consent.
        }
      }
      loaded = true;
    } catch (_) {
      loadError = l10n.couldNotReadAiHistoryOrService;
    } finally {
      busy = false;
      _notify();
    }
  }

  void _adoptStoredDocument(AiDocument value) {
    _preparedChat = null;
    _lastStored = value;
    document = AiDocument(
      sessionId,
      value.runs.map(
        (run) => run.status == AiRunStatus.running
            ? run.withResult(
                status: AiRunStatus.interrupted,
                text: run.text,
                error: l10n.thePreviousGenerationDidNotFinishIt,
                totalTokens: run.totalTokens,
              )
            : run,
      ),
      conversations: value.conversations,
      consentGrants: value.consentGrants,
    );
  }

  Future<void> _writeDocument(AiDocument next) async {
    final store = documentStore;
    if (store is VersionedAiDocumentStore) {
      try {
        await store.saveIfUnchanged(_lastStored, next);
      } on AiDocumentChanged catch (conflict) {
        _adoptStoredDocument(conflict.latest);
        _preparedSummary = null;
        dirty = false;
        saveError = conflict.message;
        rethrow;
      }
    } else {
      await store.save(next);
    }
    _lastStored = next;
  }

  Future<AiModelCatalog> _grantConsent() async => (await updateAiCatalog(
    _credentialStore,
    (latest) => latest.withRemoteProcessingConsent(granted: true),
  )).models;

  Future<void> refreshCatalog() async {
    catalog = await _credentialStore.readModels();
    _notify();
  }

  Future<AiPreparedRequest> prepare(
    AiSourceSnapshot source,
    AiRunKind kind, {
    String question = '',
    String? conversationId,
    String? serviceId,
    String? modelProfileId,
  }) async {
    if (_workspace ||
        !loaded ||
        busy ||
        dirty ||
        _disposed ||
        source.sessionId != sessionId) {
      throw AiFailure(l10n.aiIsProcessingOrDataIsNot);
    }
    catalog = await _credentialStore.readModels();
    final configuration = catalog.resolve(
      kind,
      serviceId: serviceId,
      modelProfileId: modelProfileId,
    );
    _checkDestination(configuration);
    final request = AiPreparedRequest.create(
      configuration: configuration,
      source: source,
      kind: kind,
      document: document,
      question: question,
      conversationId: conversationId,
    );
    if (kind == AiRunKind.summary) {
      _preparedSummary = (
        request: request,
        followsDefault: serviceId == null && modelProfileId == null,
      );
    } else {
      _preparedChat = request;
    }
    return request;
  }

  AiConversation _conversation(String id) => document.conversations.firstWhere(
    (conversation) => conversation.id == id,
    orElse: () => throw AiFailure(l10n.thisConversationNoLongerExistsCreateOr),
  );

  void _checkDestination(AiConfiguration config) {
    final route = provider;
    if (route is PolicyCheckedAiProvider) {
      route.check(config);
    } else {
      const AiRegionPolicy().check(config.presetId, config.baseUrl);
    }
  }

  AiConfiguration _chatConfiguration(AiConversation conversation) =>
      catalog.resolve(
        AiRunKind.chat,
        serviceId: conversation.serviceId,
        modelProfileId: conversation.modelProfileId,
      );

  Future<AiPreparedRequest> prepareChat({
    required String conversationId,
    required String question,
    AiSourceSnapshot? source,
    List<AiSourceSnapshot> sources = const [],
    AiConfiguration? displayedTarget,
  }) async {
    await _pendingDraft;
    _checkChatReady();
    _preparedChat = null;
    final epoch = _chatRevision;
    catalog = await _credentialStore.readModels();
    _checkChatReady();
    if (epoch != _chatRevision || source != null && sources.isNotEmpty) {
      throw AiFailure(l10n.chatScopeMismatch);
    }
    final conversation = _conversation(conversationId);
    final configuration = _chatConfiguration(conversation);
    _checkDestination(configuration);
    final request = AiPreparedRequest.chat(
      configuration: configuration,
      conversation: conversation,
      sources: source == null ? sources : [source],
      document: document,
      question: question,
    );
    if (displayedTarget != null) {
      if (!matchesChatTarget(request, displayedTarget)) {
        throw AiFailure(l10n.chatTargetChanged);
      }
    } else if (request.forkedFrom != null) {
      // A caller without a displayed destination cannot approve a changed route.
      throw AiFailure(l10n.chatTargetChanged);
    }
    _preparedChat = request;
    return request;
  }

  void _checkChatReady() {
    if (!_workspace || !loaded || busy || dirty || _disposed) {
      throw AiFailure(l10n.aiIsProcessingOrDataIsNot);
    }
  }

  int get chatRevision => _chatRevision;

  void invalidatePreparedChat() {
    _chatRevision++;
    _preparedChat = null;
  }

  String _target(AiConfiguration config) =>
      '${config.chatDestination}/${config.serviceRevision}';

  bool matchesChatTarget(
    AiPreparedRequest request,
    AiConfiguration displayed,
  ) =>
      request.kind == AiRunKind.chat &&
      _target(request.configuration) == _target(displayed);

  bool requiresConsent(AiPreparedRequest request) =>
      _workspace ||
      request.kind == AiRunKind.summary ||
      !catalog.hasRemoteProcessingConsent;

  bool matchesSummaryPreview(
    AiPreparedRequest request,
    AiSourceSnapshot source,
    AiConfiguration destination,
  ) =>
      request.kind == AiRunKind.summary &&
      request.sourceFingerprint == source.fingerprint &&
      _target(request.configuration) == _target(destination);

  AiConfiguration _currentTarget(
    AiPreparedRequest request, {
    required bool followsDefault,
    required AiConversation? origin,
  }) {
    final original = request.configuration;
    // The running intent pins its target. Both checks must use the selection
    // from before that write so a first turn still follows its default.
    final latest = _workspace && origin != null
        ? _chatConfiguration(origin)
        : catalog.resolve(
            request.kind,
            serviceId: followsDefault ? null : original.serviceId,
            modelProfileId: followsDefault ? null : original.modelProfileId,
          );
    _checkDestination(latest);
    if (_target(latest) != _target(original)) {
      throw AiFailure(
        request.kind == AiRunKind.summary
            ? l10n.summaryReviewChanged
            : l10n.chatTargetChanged,
      );
    }
    return latest;
  }

  /// Workspace consent is the send gesture on the displayed target and scope.
  // A failed final write is retryable without contacting the provider again.
  // Only the run that created the pending action may complete it.
  ({String id, Future<void> Function(AiRun) action})? _firstSummarySave;

  Future<void> run(
    AiPreparedRequest request, {
    required bool consent,
    Future<void> Function(AiRun)? onFirstSummarySaved,
  }) async {
    if (_workspace) {
      await _pendingDraft;
      _checkChatReady();
    }
    if (request.kind == AiRunKind.chat && !identical(request, _preparedChat)) {
      throw AiFailure(l10n.chatTargetChanged);
    }
    final needsConsent = requiresConsent(request);
    final legacyChat = !_workspace && request.kind == AiRunKind.chat;
    if ((needsConsent && !consent) ||
        !loaded ||
        busy ||
        dirty ||
        _disposed ||
        (!_workspace && request.ownerRecordingId != sessionId)) {
      return;
    }
    if (document.runs.length >= 200) {
      throw AiFailure(l10n.aiHistoryHasReachedItsLimitDelete);
    }
    final origin = request.kind == AiRunKind.chat
        ? _conversation(request.forkedFrom ?? request.conversationId!)
        : null;
    if (request.forkedFrom != null &&
        document.conversations.length >= aiMaximumConversations) {
      throw AiFailure(l10n.theConversationLimitHasBeenReachedDelete);
    }
    final followsDefault =
        request.kind == AiRunKind.summary &&
        _preparedSummary?.followsDefault == true;
    if (request.kind == AiRunKind.summary) {
      if (!identical(request, _preparedSummary?.request)) {
        throw AiFailure(l10n.summaryReviewChanged);
      }
      _preparedSummary = null;
    }
    busy = true;
    saveError = null;
    final cancel = AiCancellation();
    _cancellation = cancel;
    final config = request.configuration;
    try {
      catalog = await _credentialStore.readModels();
      _currentTarget(request, followsDefault: followsDefault, origin: origin);
      if (request.kind == AiRunKind.chat) {
        if (!identical(request, _preparedChat)) {
          throw AiFailure(l10n.chatTargetChanged);
        }
        _preparedChat = null;
      }
      if (legacyChat && !catalog.hasRemoteProcessingConsent && !consent) {
        busy = false;
        _cancellation = null;
        _notify();
        return;
      }
    } catch (_) {
      busy = false;
      _cancellation = null;
      _notify();
      rethrow;
    }
    if (legacyChat && !catalog.hasRemoteProcessingConsent) {
      try {
        catalog = await _grantConsent();
      } catch (_) {
        saveError = l10n.couldNotSaveConsentToSendData;
        busy = false;
        _cancellation = null;
        _notify();
        return;
      }
    }
    final run = AiRun(
      id: newAiId(),
      kind: request.kind,
      status: AiRunStatus.running,
      question: request.question,
      text: '',
      sourceFingerprint: request.sourceFingerprint,
      summaryContentFingerprint: request.kind == AiRunKind.summary
          ? request.source?.summaryContentFingerprint
          : null,
      textLayer: request.sources.map((s) => s.textLayer).toSet().join(' / '),
      hasGaps: request.sources.any((s) => s.hasGaps),
      model: config.modelName,
      endpoint: config.endpoint.toString(),
      serviceId: config.serviceId,
      modelProfileId: config.modelProfileId,
      conversationId: request.conversationId,
      chatDestination: request.kind == AiRunKind.chat
          ? config.chatDestination
          : null,
      createdAt: DateTime.now(),
    );
    final previous = document;
    document = AiDocument(
      sessionId,
      [...document.runs, run],
      conversations: _submittedChats(request, origin, run.createdAt),
      consentGrants: document.consentGrants,
    );
    _notify();
    _active.add(run.id);
    try {
      var text = '';
      int? totalTokens;
      var finished = false;
      try {
        await _writeDocument(document);
        _activity.add(null);
      } catch (error) {
        if (error is! AiDocumentChanged) {
          document = previous;
          saveError = l10n.couldNotSaveGenerationStatusNothingWas;
        }
        return;
      }
      // Saving the running intent may overlap a settings or network change. Check
      // again after that await, preserving unsent text if the approved target vanished.
      final AiCredentials credentials;
      try {
        final current = await _credentialStore.read();
        catalog = current.models;
        final target = _currentTarget(
          request,
          followsDefault: followsDefault,
          origin: origin,
        );
        credentials = current.resolve(
          request.kind,
          serviceId: target.serviceId,
          modelProfileId: target.modelProfileId,
        );
        if (legacyChat && !catalog.hasRemoteProcessingConsent) {
          throw AiFailure(l10n.couldNotSaveConsentToSendData);
        }
      } catch (_) {
        document = previous;
        dirty = true;
        await _save();
        rethrow;
      }
      final summary = request.kind == AiRunKind.summary
          ? SummaryInvocation.start(run.id)
          : null;
      final quality = summary == null
          ? null
          : SummaryQuality(request.source!.text);
      // Buffer only summary deltas. Publish the first text immediately, then
      // bound document copies and notifications even on very fast SSE streams.
      final pending = StringBuffer();
      Timer? preview;
      void drain() {
        preview?.cancel();
        preview = null;
        if (pending.isEmpty) return;
        text += pending.toString();
        pending.clear();
      }

      void publish() {
        drain();
        if (quality?.holdPreview(text) ?? false) return;
        _replace(
          run.withResult(
            status: AiRunStatus.running,
            text: text,
            totalTokens: totalTokens,
          ),
        );
      }

      try {
        cancel.check();
        await for (final event in provider.generate(
          credentials,
          request.messages,
          cancel,
          summary: summary,
        )) {
          cancel.check();
          if (text.length + pending.length + event.text.length >
              aiMaximumOutputCharacters) {
            throw AiFailure(l10n.theOutputExceedsTheSafetyLimitAnd);
          }
          if (finished) {
            throw AiFailure(l10n.theServiceContinuedSendingDataAfterCompletion);
          }
          pending.write(event.text);
          totalTokens = event.totalTokens ?? totalTokens;
          finished = finished || event.finished;
          if (summary == null || (text.isEmpty && pending.isNotEmpty)) {
            publish();
          } else if (pending.isNotEmpty) {
            preview ??= Timer(const Duration(milliseconds: 100), publish);
          }
        }
        drain();
        cancel.check();
        if (!finished || text.trim().isEmpty) {
          throw AiFailure(l10n.theResponseDidNotFinishTryAgain);
        }
        summary?.finished();
        final review = quality?.needsReview(text) ?? false;
        _replace(
          run.withResult(
            status: review ? AiRunStatus.failed : AiRunStatus.complete,
            error: review ? AiRun.summaryReviewError : null,
            text: text,
            totalTokens: totalTokens,
            citations: review ? const [] : request.resolveCitations(text),
          ),
        );
        _pendingMetrics = summary;
      } catch (error) {
        drain();
        summary?.failed(run.id, cancelled: cancel.isCancelled);
        // Stopping a runaway answer must not expand it into the reading pane.
        // Keep the real interruption status and every received character.
        final review = quality?.hasProcessLeak(text) ?? false;
        _replace(
          run.withResult(
            status: cancel.isCancelled
                ? AiRunStatus.interrupted
                : AiRunStatus.failed,
            text: text,
            totalTokens: totalTokens,
            error: review
                ? AiRun.summaryReviewError
                : error is AiFailure
                ? error.message
                : l10n.generationFailedCheckTheNetworkOrService,
          ),
          restoreDraft: _workspace ? origin?.draft : null,
        );
      } finally {
        if (onFirstSummarySaved != null &&
            run.kind == AiRunKind.summary &&
            document.runs.last.status == AiRunStatus.complete &&
            !previous.runs.any(
              (r) =>
                  r.kind == AiRunKind.summary &&
                  r.status == AiRunStatus.complete,
            )) {
          _firstSummarySave = (id: run.id, action: onFirstSummarySaved);
        }
        dirty = true;
        await _save();
      }
    } finally {
      busy = false;
      _cancellation = null;
      _active.remove(run.id);
      _notify();
      _activity.add(null);
    }
  }

  // Persist a fork and its first running turn together. Cancelling the initial
  // consent sheet or rolling back an unsent turn must leave the old chat intact.
  List<AiConversation> _submittedChats(
    AiPreparedRequest request,
    AiConversation? origin,
    DateTime now,
  ) {
    if (origin == null) return document.conversations;
    final config = request.configuration;
    final fork = request.forkedFrom != null;
    final chat = fork
        ? AiConversation(
            id: request.conversationId!,
            title: l10n.newConversation,
            records: origin.records,
            draft: _workspace ? origin.draft : '',
            createdAt: now,
            updatedAt: now,
          )
        : origin;
    final submitted = chat.copyWith(
      title: chat.title == l10n.newConversation
          ? _conversationTitle(request.question)
          : chat.title,
      updatedAt: now,
      draft: _workspace && chat.draft.trim() == request.question ? '' : null,
      sentTarget: config.chatDestination,
      serviceId: config.serviceId,
      modelProfileId: config.modelProfileId,
    );
    return [
      for (final entry in document.conversations)
        if (entry.id == submitted.id)
          submitted
        else if (_workspace && entry.id == request.forkedFrom)
          entry.copyWith(draft: '')
        else
          entry,
      if (fork) submitted,
    ];
  }

  String _conversationTitle(String question) {
    final normalized = question.replaceAll(RegExp(r'\s+'), ' ').trim();
    return normalized.length <= 24
        ? normalized
        : '${normalized.substring(0, 24)}…';
  }

  Map<String, String> _scope(
    String? id,
    String? title,
    Map<String, String> records,
  ) {
    if (id == null && title == null) return records;
    if (id == null || records.isNotEmpty) {
      throw AiFailure(l10n.chatScopeMismatch);
    }
    return {id: title ?? id};
  }

  Future<String> createConversation({
    String? recordId,
    String? recordTitle,
    Map<String, String> records = const {},
    String? serviceId,
    String? modelProfileId,
  }) async {
    if (_workspace) await _pendingDraft;
    if (!loaded || busy || dirty || _disposed) {
      throw AiFailure(l10n.aiIsProcessingWaitBeforeStartingA);
    }
    if (document.conversations.length >= aiMaximumConversations) {
      throw AiFailure(l10n.theConversationLimitHasBeenReachedDelete);
    }
    final now = DateTime.now();
    final conversation = AiConversation(
      id: newAiId(),
      title: l10n.newConversation,
      records: _scope(recordId, recordTitle, records),
      serviceId: serviceId,
      modelProfileId: modelProfileId,
      createdAt: now,
      updatedAt: now,
    );
    final next = AiDocument(
      sessionId,
      document.runs,
      conversations: [...document.conversations, conversation],
      consentGrants: document.consentGrants,
    );
    await _commitEdit(next);
    return conversation.id;
  }

  /// Only a picker can supply the destination the user chose. A refreshed
  /// catalog or the model shown at send time cannot authorize a switch.
  Future<void> configureConversation(
    String id, {
    String? recordId,
    String? recordTitle,
    Map<String, String>? records,
    String? serviceId,
    String? modelProfileId,
    AiConfiguration? selectedModel,
  }) async {
    if (_workspace) await _pendingDraft;
    if (!loaded || busy || dirty || _disposed) {
      throw AiFailure(l10n.aiIsProcessingOrDataIsNot);
    }
    final old = _conversation(id);
    final nextScope = records == null && recordId == null && recordTitle == null
        ? old.records
        : _scope(recordId, recordTitle, records ?? const {});
    final sameScope =
        nextScope.length == old.records.length &&
        nextScope.keys.every(old.records.containsKey);
    if (sameScope &&
        serviceId == old.serviceId &&
        modelProfileId == old.modelProfileId) {
      return;
    }
    final hasHistory =
        old.sentTarget != null ||
        document.runs.any((run) => run.conversationId == id);
    if (!sameScope && (!_workspace || hasHistory)) {
      throw AiFailure(l10n.chatStartNewForScope);
    }
    if (selectedModel != null) {
      final target = catalog.resolve(
        AiRunKind.chat,
        serviceId: serviceId,
        modelProfileId: modelProfileId,
      );
      if (_target(target) != _target(selectedModel)) {
        throw AiFailure(l10n.chatTargetChanged);
      }
    } else if (hasHistory) {
      throw AiFailure(l10n.chatTargetChanged);
    }
    final next = AiConversation(
      id: id,
      title: old.title,
      createdAt: old.createdAt,
      updatedAt: DateTime.now(),
      records: sameScope ? old.records : nextScope,
      draft: old.draft,
      serviceId: serviceId,
      modelProfileId: modelProfileId,
      sentTarget: old.sentTarget,
      continuationTarget: old.sentTarget == null
          ? null
          : selectedModel?.chatDestination,
    );
    await _commitConversation(next);
    invalidatePreparedChat();
  }

  /// Draft writes from consecutive keystrokes are applied in arrival order.
  Future<void> saveDraft(String id, String draft) {
    final write = _pendingDraft.then((_) async {
      _checkChatReady();
      final conversation = _conversation(id);
      if (draft == conversation.draft) return;
      await _commitConversation(
        conversation.copyWith(draft: draft, updatedAt: DateTime.now()),
      );
    });
    _pendingDraft = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  Future<void> _commitConversation(AiConversation updated) => _commitEdit(
    AiDocument(
      sessionId,
      document.runs,
      conversations: document.conversations.map(
        (c) => c.id == updated.id ? updated : c,
      ),
      consentGrants: document.consentGrants,
    ),
  );

  Future<void> renameConversation(String id, String title) async {
    if (_workspace) await _pendingDraft;
    if (!loaded || busy || dirty || _disposed) {
      throw AiFailure(l10n.aiIsProcessingWaitBeforeStartingA);
    }
    title = title.trim();
    if (title.isEmpty || title.length > 80) {
      throw AiFailure(l10n.conversationTitlesMustContainCharacters);
    }
    final next = AiDocument(
      sessionId,
      document.runs,
      conversations: document.conversations.map(
        (value) => value.id == id
            ? value.copyWith(title: title, updatedAt: DateTime.now())
            : value,
      ),
      consentGrants: document.consentGrants,
    );
    await _commitEdit(next);
  }

  Future<void> deleteConversation(String id) async {
    if (_workspace) await _pendingDraft;
    if (!loaded || busy || dirty || _disposed) return;
    final next = AiDocument(
      sessionId,
      document.runs.where((run) => run.conversationId != id),
      conversations: document.conversations.where((value) => value.id != id),
      consentGrants: document.consentGrants,
    );
    await _commitEdit(next);
    if (_preparedChat?.conversationId == id ||
        _preparedChat?.forkedFrom == id) {
      invalidatePreparedChat();
    }
  }

  Future<void> _commitEdit(AiDocument next) async {
    busy = true;
    _notify();
    try {
      await _writeDocument(next);
      document = next;
    } finally {
      busy = false;
      _notify();
    }
  }

  void _replace(AiRun value, {String? restoreDraft}) {
    document = AiDocument(
      sessionId,
      document.runs.map((run) => run.id == value.id ? value : run),
      conversations: restoreDraft == null || restoreDraft.isEmpty
          ? document.conversations
          : document.conversations.map(
              (c) => c.id == value.conversationId && c.draft.isEmpty
                  ? c.copyWith(draft: restoreDraft)
                  : c,
            ),
      consentGrants: document.consentGrants,
    );
    _notify();
  }

  void cancel() => _cancellation?.cancel();

  Future<void> _save() async {
    try {
      await _writeDocument(document);
      dirty = false;
      saveError = null;
      _pendingMetrics?.saved();
      _pendingMetrics = null;
    } on AiDocumentChanged {
      _pendingMetrics?.saveFailed();
      _pendingMetrics = null;
      _firstSummarySave = null;
      // Already refreshed. Retrying a stale result would restore deleted data.
    } catch (_) {
      _pendingMetrics?.saveFailed();
      saveError = l10n.theResultHasNotBeenSavedCopy;
      return;
    }
    final pending = _firstSummarySave;
    _firstSummarySave = null;
    final saved = document.runs.lastOrNull;
    if (pending != null &&
        saved != null &&
        saved.id == pending.id &&
        !_disposed) {
      await pending.action(saved);
    }
  }

  Future<void> retrySave() async {
    if (busy || !dirty || _disposed) return;
    busy = true;
    _notify();
    try {
      await _save();
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> clear(AiRunKind kind) async {
    if (!loaded || busy || dirty || _disposed) return;
    busy = true;
    _notify();
    final next = AiDocument(
      sessionId,
      document.runs.where((run) => run.kind != kind),
      conversations: kind == AiRunKind.chat ? const [] : document.conversations,
      consentGrants: document.consentGrants,
    );
    try {
      await _writeDocument(next);
      document = next;
      if (kind == AiRunKind.chat) invalidatePreparedChat();
      dirty = false;
      saveError = null;
    } on AiDocumentChanged {
      // The newly loaded document may include content the user never reviewed.
    } catch (_) {
      saveError = l10n.couldNotDeleteAiContentExistingContent;
    } finally {
      busy = false;
      _notify();
    }
  }

  void dispose() {
    invalidatePreparedChat();
    cancel();
    _firstSummarySave = null;
    _disposed = true;
    unawaited(_changes.close());
  }
}
