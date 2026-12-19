import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:momentai/l10n/app_localization.dart';

import 'ai_models.dart';
import 'ai_ports.dart';
import 'ai_presets.dart';
import 'ai_provider.dart';
import 'ai_request.dart';

/// Platform-neutral state machine; no recording gateway or widget dependency.
class AiSessionEngine {
  AiSessionEngine({
    required this.sessionId,
    required this.provider,
    required this.credentialStore,
    required this.documentStore,
  }) : _workspace = false,
       document = AiDocument(sessionId, const []);

  AiSessionEngine.chat({
    required this.provider,
    required this.credentialStore,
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
  final AiCredentialStore credentialStore;
  final AiDocumentStore documentStore;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  AiDocument document;
  late AiDocument _lastStored;
  AiCredentialCatalog catalog = AiCredentialCatalog.empty();
  bool loaded = false;
  bool busy = false;
  bool dirty = false;
  String? loadError;
  String? saveError;
  AiCancellation? _cancellation;
  bool _disposed = false;
  Future<void>? _initialLoad;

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
        credentialStore.read(),
      ]);
      final value = values[0] as AiDocument;
      catalog = values[1] as AiCredentialCatalog;
      _adoptStoredDocument(value);
      if (!_workspace &&
          !catalog.hasRemoteProcessingConsent &&
          document.consentGrants.any((grant) => grant.scopeVersion == 1)) {
        try {
          catalog = await updateAiCatalog(
            credentialStore,
            (latest) => latest.withRemoteProcessingConsent(granted: true),
          );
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

  Future<void> refreshCatalog() async {
    catalog = await credentialStore.read();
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
    catalog = await credentialStore.read();
    final credentials = catalog.resolve(
      kind,
      serviceId: serviceId,
      modelProfileId: modelProfileId,
    );
    _checkDestination(credentials.configuration);
    final request = AiPreparedRequest.create(
      credentials: credentials,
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

  AiCredentials _chatCredentials(AiConversation conversation) =>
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
  }) async {
    await _pendingDraft;
    _checkChatReady();
    _preparedChat = null;
    final epoch = _chatRevision;
    catalog = await credentialStore.read();
    _checkChatReady();
    if (epoch != _chatRevision || source != null && sources.isNotEmpty) {
      throw AiFailure(l10n.chatScopeMismatch);
    }
    final conversation = _conversation(conversationId);
    final credentials = _chatCredentials(conversation);
    _checkDestination(credentials.configuration);
    if (conversation.sentTarget != null &&
        conversation.sentTarget != _destination(credentials.configuration)) {
      throw AiFailure(l10n.chatStartNewForScope);
    }
    final request = AiPreparedRequest.chat(
      credentials: credentials,
      conversation: conversation,
      sources: source == null ? sources : [source],
      document: document,
      question: question,
    );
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

  String _destination(AiConfiguration config) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            config.apiKind.name,
            config.serviceId,
            config.modelProfileId,
            config.endpoint.toString(),
            config.model,
          ]),
        ),
      )
      .toString();

  String _target(AiConfiguration config) =>
      '${_destination(config)}/${config.serviceRevision}';

  bool matchesChatTarget(
    AiPreparedRequest request,
    AiConfiguration displayed,
  ) =>
      _workspace &&
      request.kind == AiRunKind.chat &&
      _target(request.credentials.configuration) == _target(displayed);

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
      _target(request.credentials.configuration) == _target(destination);

  Future<AiCredentials> _currentTarget(
    AiPreparedRequest request, {
    bool followsDefault = false,
  }) async {
    catalog = await credentialStore.read();
    final original = request.credentials.configuration;
    final latest = _workspace
        ? _chatCredentials(_conversation(request.conversationId!))
        : catalog.resolve(
            request.kind,
            serviceId: followsDefault ? null : original.serviceId,
            modelProfileId: followsDefault ? null : original.modelProfileId,
          );
    _checkDestination(latest.configuration);
    if (_target(latest.configuration) != _target(original)) {
      throw AiFailure(
        request.kind == AiRunKind.summary
            ? l10n.summaryReviewChanged
            : l10n.chatTargetChanged,
      );
    }
    return latest;
  }

  /// Workspace consent is the send gesture on the displayed target and scope.
  Future<void> run(AiPreparedRequest request, {required bool consent}) async {
    if (_workspace) {
      await _pendingDraft;
      _checkChatReady();
      if (!identical(request, _preparedChat)) {
        throw AiFailure(l10n.chatTargetChanged);
      }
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
    var credentials = request.credentials;
    final config = credentials.configuration;
    try {
      credentials = await _currentTarget(
        request,
        followsDefault: followsDefault,
      );
      if (_workspace && !identical(request, _preparedChat)) {
        throw AiFailure(l10n.chatTargetChanged);
      }
      if (_workspace) _preparedChat = null;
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
        catalog = await updateAiCatalog(
          credentialStore,
          (latest) => latest.withRemoteProcessingConsent(granted: true),
        );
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
      textLayer: request.sources.map((s) => s.textLayer).toSet().join(' / '),
      hasGaps: request.sources.any((s) => s.hasGaps),
      model: config.modelName,
      endpoint: config.endpoint.toString(),
      serviceId: config.serviceId,
      modelProfileId: config.modelProfileId,
      conversationId: request.conversationId,
      createdAt: DateTime.now(),
    );
    final previous = document;
    final now = DateTime.now();
    final conversations = document.conversations.map((conversation) {
      if (conversation.id != request.conversationId) return conversation;
      final title =
          conversation.title == l10n.newConversation &&
              request.question.isNotEmpty
          ? _conversationTitle(request.question)
          : conversation.title;
      return conversation.copyWith(
        title: title,
        updatedAt: now,
        draft: _workspace && conversation.draft.trim() == request.question
            ? ''
            : null,
        sentTarget: _workspace ? _destination(config) : null,
        serviceId: _workspace ? config.serviceId : null,
        modelProfileId: _workspace ? config.modelProfileId : null,
      );
    }).toList();
    document = AiDocument(
      sessionId,
      [...document.runs, run],
      conversations: conversations,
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
      try {
        credentials = await _currentTarget(
          request,
          followsDefault: followsDefault,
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
      try {
        cancel.check();
        await for (final event in provider.generate(
          credentials,
          request.messages,
          cancel,
        )) {
          cancel.check();
          if (text.length + event.text.length > aiMaximumOutputCharacters) {
            throw AiFailure(l10n.theOutputExceedsTheSafetyLimitAnd);
          }
          if (finished) {
            throw AiFailure(l10n.theServiceContinuedSendingDataAfterCompletion);
          }
          text += event.text;
          totalTokens = event.totalTokens ?? totalTokens;
          finished = finished || event.finished;
          _replace(
            run.withResult(
              status: AiRunStatus.running,
              text: text,
              totalTokens: totalTokens,
            ),
          );
        }
        cancel.check();
        if (!finished || text.trim().isEmpty) {
          throw AiFailure(l10n.theResponseDidNotFinishTryAgain);
        }
        _replace(
          run.withResult(
            status: AiRunStatus.complete,
            text: text,
            totalTokens: totalTokens,
            citations: request.resolveCitations(text),
          ),
        );
      } catch (error) {
        final originalDraft = previous.conversations
            .where((c) => c.id == run.conversationId)
            .firstOrNull
            ?.draft;
        _replace(
          run.withResult(
            status: cancel.isCancelled
                ? AiRunStatus.interrupted
                : AiRunStatus.failed,
            text: text,
            totalTokens: totalTokens,
            error: error is AiFailure
                ? error.message
                : l10n.generationFailedCheckTheNetworkOrService,
          ),
          restoreDraft: _workspace && !cancel.isCancelled
              ? originalDraft
              : null,
        );
      } finally {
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

  Future<void> configureConversation(
    String id, {
    String? recordId,
    String? recordTitle,
    Map<String, String> records = const {},
    String? serviceId,
    String? modelProfileId,
  }) async {
    await _pendingDraft;
    _checkChatReady();
    final old = _conversation(id);
    final nextScope = _scope(recordId, recordTitle, records);
    final sameScope =
        nextScope.length == old.records.length &&
        nextScope.keys.every(old.records.containsKey);
    if (sameScope &&
        serviceId == old.serviceId &&
        modelProfileId == old.modelProfileId) {
      return;
    }
    if (document.runs.any((run) => run.conversationId == id)) {
      throw AiFailure(l10n.chatStartNewForScope);
    }
    final next = AiConversation(
      id: id,
      title: old.title,
      createdAt: old.createdAt,
      updatedAt: DateTime.now(),
      records: nextScope,
      draft: old.draft,
      serviceId: serviceId,
      modelProfileId: modelProfileId,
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
    if (_workspace && _preparedChat?.conversationId == id) {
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
    } on AiDocumentChanged {
      // Already refreshed. Retrying a stale result would restore deleted data.
    } catch (_) {
      saveError = l10n.theResultHasNotBeenSavedCopy;
    }
  }

  Future<void> retrySave() async {
    if (busy || !dirty || _disposed) return;
    busy = true;
    _notify();
    await _save();
    busy = false;
    _notify();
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
    _disposed = true;
    unawaited(_changes.close());
  }
}
