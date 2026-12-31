import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_ports.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/ai/ai_session_engine.dart';
import 'package:momentai/core/ai/ai_storage.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';

void main() {
  late _Catalog keys;
  late _Provider provider;
  late Directory support;
  late AiSessionEngine engine;
  AiSessionEngine open() {
    final services = AiServices(
      credentials: keys,
      provider: provider,
      documentStore: (_) =>
          throw StateError('Chat must never open session storage'),
      chatDocumentStore: AppChatDocumentStore(() async => support),
    );
    final instance = services.createChatEngine();
    addTearDown(instance.dispose);
    return instance;
  }

  setUp(() async {
    keys = _Catalog();
    provider = _Provider();
    support = await Directory.systemTemp.createTemp('moment-chat-test');
    addTearDown(() => support.delete(recursive: true));
    engine = open();
    await engine.ensureLoaded();
  });

  test(
    'linked history survives a locale change only for the same ordered content',
    () async {
      final previous = applicationLocale;
      addTearDown(() => setApplicationLocale(previous));
      setApplicationLanguage('zh');
      final zh = l10n;
      setApplicationLanguage('en');
      final en = l10n;

      AiSourceSnapshot source(
        AppLocalizations strings, {
        String? title,
        String text = 'Original words',
        String? layer,
        String speaker = 'Ada',
        bool gaps = false,
      }) => AiSourceSnapshot(
        sessionId: 'a',
        text: text,
        title: title ?? strings.untitledRecording,
        usesFallbackTitle: title == null,
        textLayer: layer ?? strings.refinedTextWithSomeOriginalSegments,
        hasGaps: gaps,
        speakerText: {
          'displayNames': [speaker],
        },
      );
      AiSourceSnapshot second(AppLocalizations strings) => AiSourceSnapshot(
        sessionId: 'b',
        title: 'Both',
        text: 'Other words',
        textLayer: strings.originalTranscript,
        hasGaps: false,
      );
      final id = await engine.createConversation(
        records: {'a': zh.untitledRecording, 'b': 'Both'},
      );
      final initial = await engine.prepareChat(
        conversationId: id,
        question: 'Old question',
        sources: [source(zh), second(zh)],
      );
      await engine.run(initial, consent: true);
      Future<AiPreparedRequest> prepare(AiSourceSnapshot first) =>
          engine.prepareChat(
            conversationId: id,
            question: 'Follow up',
            sources: [first, second(en)],
          );
      final same = await prepare(source(en));
      expect(same.historyCount, 1);
      expect(same.sourceFingerprint, initial.sourceFingerprint);
      String oldDigest(AiSourceSnapshot snapshot) =>
          snapshot.fingerprintWithLabels(
            title: snapshot.title,
            textLayer: snapshot.textLayer,
          );
      String oldPair(AiSourceSnapshot a, AiSourceSnapshot b) =>
          aiSourceSetFingerprint([oldDigest(a), oldDigest(b)]);
      expect(
        same.sourceVersions.matches(oldPair(source(zh), second(zh))),
        isTrue,
      );
      expect(
        same.sourceVersions.matches(oldPair(source(en), second(en))),
        isTrue,
      );
      expect(
        same.sourceVersions.matches(oldPair(source(zh), second(en))),
        isFalse,
      );
      expect(
        same.sourceVersions.matches(oldPair(second(en), source(en))),
        isFalse,
      );
      for (final change in [
        source(en, title: 'A new title'),
        source(en, title: zh.untitledRecording),
        source(en, text: 'Updated words'),
        source(en, layer: en.originalTranscript),
        source(en, layer: en.refinedText),
        source(en, speaker: 'Grace'),
        source(en, gaps: true),
      ]) {
        final next = await prepare(change);
        expect(next.historyCount, 0);
        expect(next.preview, isNot(contains('Old question')));
        expect(next.sourceFingerprint, isNot(initial.sourceFingerprint));
      }
      final stored = engine.document.toMap();
      final conversation = (stored['conversations'] as List).single as Map;
      conversation['records'] = {'b': 'Both', 'a': zh.untitledRecording};
      await engine.documentStore.save(
        AiDocument.fromMap(stored, engine.sessionId),
      );
      await engine.load();
      final reversed = await prepare(source(en));
      expect(reversed.sources.map((s) => s.sessionId), ['b', 'a']);
      expect(reversed.historyCount, 0);
      expect(reversed.sourceFingerprint, isNot(initial.sourceFingerprint));
    },
  );

  test(
    'general chat sends only current question and its own accepted turns',
    () async {
      final linked = await engine.createConversation(
        records: {'a': 'Secret title A', 'b': 'Secret title B'},
      );
      final request = await engine.prepareChat(
        conversationId: linked,
        question: 'private question',
        sources: [_source('b', 'Secret text B'), _source('a', 'Secret text A')],
      );
      expect(request.sources.map((s) => s.sessionId), ['a', 'b']);
      expect(request.preview, contains('Secret text A'));
      await engine.run(request, consent: true);

      final general = await engine.createConversation();
      final ordinary = await engine.prepareChat(
        conversationId: general,
        question: 'hello',
      );
      expect(ordinary.source, isNull);
      expect(ordinary.sources, isEmpty);
      expect(ordinary.messages.map((m) => m.toMap()), [
        {'role': 'user', 'content': 'hello'},
      ]);
      expect(engine.requiresConsent(ordinary), isTrue);
      await engine.run(ordinary, consent: false);
      expect(provider.sent, hasLength(1));
      await engine.run(ordinary, consent: true);
      final second = await engine.prepareChat(
        conversationId: general,
        question: 'continue',
      );
      expect(second.historyCount, 1);
      expect(second.messages.map((m) => m.content), [
        'hello',
        'answer 2',
        'continue',
      ]);
      expect(engine.requiresConsent(second), isTrue);
      expect(keys.catalog.hasRemoteProcessingConsent, isFalse);
      engine.invalidatePreparedChat();
      final resumed = await engine.prepareChat(
        conversationId: general,
        question: 'again',
      );
      expect(engine.requiresConsent(resumed), isTrue);
      final persisted = await File(
        '${support.path}/momentai_chat/${FileAiDocumentStore.fileName}',
      ).readAsString();
      expect(persisted, isNot(contains('fixture-api-key')));
      expect(persisted, isNot(contains('Secret text A')));
      expect(persisted, contains('Secret title A'));
    },
  );

  test(
    'missing, extra, duplicate and empty linked sources never reach provider',
    () async {
      final ordinary = await engine.createConversation();
      final a = _source('a', 'text a'),
          b = _source('b', 'text b'),
          c = _source('c', 'text c');
      await expectLater(
        engine.prepareChat(conversationId: ordinary, question: 'q', source: a),
        throwsA(isA<AiFailure>()),
      );
      final linked = await engine.createConversation(
        records: {'a': 'A', 'b': 'B'},
      );
      for (final wrong in <List<AiSourceSnapshot>>[
        [],
        [a],
        [a, a],
        [a, c],
        [a, b, c],
        [a, _source('b', '  ')],
      ]) {
        await expectLater(
          engine.prepareChat(
            conversationId: linked,
            question: 'q',
            sources: wrong,
          ),
          throwsA(isA<AiFailure>()),
        );
      }
      expect(provider.sent, isEmpty);
      final initial = await engine.prepareChat(
        conversationId: linked,
        question: 'first',
        sources: [a, b],
      );
      await engine.run(initial, consent: true);
      final updated = await engine.prepareChat(
        conversationId: linked,
        question: 'second',
        sources: [a, _source('b', 'edited')],
      );
      expect(updated.historyCount, 0);
      expect(engine.requiresConsent(updated), isTrue);
      await expectLater(
        engine.configureConversation(linked, records: {'a': 'A'}),
        throwsA(isA<AiFailure>()),
      );
      await expectLater(
        engine.configureConversation(
          linked,
          records: {'a': 'A', 'b': 'B'},
          serviceId: 's',
          modelProfileId: 'other',
        ),
        throwsA(isA<AiFailure>()),
      );
    },
  );

  test(
    'verbatim citations survive reopening and match only a unique selected passage',
    () async {
      const first = AiSourceSegment(
        segmentId: 'private-segment-A',
        startSample: 240000,
        text: '本周先完成访谈。下周排期另议。',
      );
      const second = AiSourceSegment(
        segmentId: 'private-segment-B',
        startSample: 480000,
        text: '邀请产品组参与。下周排期另议。',
      );
      final a = AiSourceSnapshot(
        sessionId: 'a',
        title: '访谈 A',
        text: first.text,
        textLayer: 'live',
        hasGaps: false,
        segments: [first],
      );
      final b = AiSourceSnapshot(
        sessionId: 'b',
        title: '访谈 B',
        text: second.text,
        textLayer: 'live',
        hasGaps: false,
        segments: [second],
      );
      final id = await engine.createConversation(
        records: {'a': a.title, 'b': b.title},
      );
      final request = await engine.prepareChat(
        conversationId: id,
        question: '下一步？',
        sources: [a, b],
      );
      final withoutAnchors = AiSourceSnapshot(
        sessionId: 'a',
        title: a.title,
        text: first.text,
        textLayer: 'live',
        hasGaps: false,
      );
      expect(a.payload, withoutAnchors.payload);
      expect(a.fingerprint, withoutAnchors.fingerprint);
      expect(request.preview, isNot(contains(first.segmentId)));
      provider.answer =
          '建议「邀请产品组参与」，原计划是“本周先完成访谈”。原话也说“先完成访谈”。'
          '共同话题「下周排期另议」，未经证实「预算充足」；[99:59](record:other)。';
      await engine.run(request, consent: true);
      final restored = open();
      await restored.ensureLoaded();
      final run = restored.document.runs.single;
      expect(run.text, provider.answer);
      expect(run.citations.map((c) => c.sessionId), ['b', 'a']);
      final cite = run.citations.first;
      expect(
        cite.matchesSegment(
          segmentId: second.segmentId,
          startSample: second.startSample,
          text: second.text,
        ),
        isTrue,
      );
      expect(
        cite.matchesSegment(
          segmentId: second.segmentId,
          startSample: second.startSample + 1,
          text: second.text,
        ),
        isFalse,
      );
      expect(
        cite.matchesSegment(
          segmentId: second.segmentId,
          startSample: second.startSample,
          text: '已经修改',
        ),
        isFalse,
      );
      expect(cite.toMap().values, isNot(contains(second.text)));

      final edited = run.toMap()
        ..['citations'] = [
          {...cite.toMap(), 'sessionId': 'not-selected'},
          {...cite.toMap(), 'startSample': -1},
          cite.toMap(),
        ];
      final archive = restored.document.toMap()..['runs'] = [edited];
      final read = AiDocument.fromMap(archive, aiChatWorkspaceId).runs.single;
      expect(read.citations.map((c) => c.sessionId), ['b']);
      edited['promptVersion'] = 4;
      expect(
        AiDocument.fromMap(archive, aiChatWorkspaceId).runs.single.citations,
        isEmpty,
      );
      expect(
        AiDocument.fromMap(archive, aiChatWorkspaceId).runs.single.text,
        provider.answer,
      );
    },
  );

  test(
    'no citation when text has no timed match or the quote occurs twice',
    () async {
      final id = await engine.createConversation(recordId: 'a');
      final source = AiSourceSnapshot(
        sessionId: 'a',
        title: 'test',
        textLayer: 'live',
        text: '重叠内容；重叠内容。只有全文存在。',
        hasGaps: false,
        segments: [
          const AiSourceSegment(
            segmentId: 'one',
            startSample: 0,
            text: '重叠内容。',
          ),
          const AiSourceSegment(
            segmentId: 'two',
            startSample: 32000,
            text: '不在发送文字里。',
          ),
        ],
      );
      final request = await engine.prepareChat(
        conversationId: id,
        question: '?',
        source: source,
      );
      expect(
        request.resolveCitations('「重叠内容」「只有全文存在」「不在发送文字里」「完全杜撰」 00:02 #two'),
        isEmpty,
      );
    },
  );

  test(
    'draft, selected records, chosen model and conversation history survive reopening',
    () async {
      final id = await engine.createConversation(
        recordId: 'a',
        recordTitle: 'Interview',
      );
      await Future.wait([
        engine.saveDraft(id, 'one'),
        engine.saveDraft(id, 'two'),
        engine.saveDraft(id, 'three'),
      ]);
      await engine.configureConversation(
        id,
        records: {'b': 'B'},
        serviceId: 's',
        modelProfileId: 'other',
      );
      var restored = open();
      await restored.ensureLoaded();
      final chat = restored.document.conversations.single;
      expect(chat.id, id);
      expect(chat.recordTitle, 'B');
      expect(chat.draft, 'three');
      expect(chat.serviceId, 's');
      expect(chat.modelProfileId, 'other');
      await restored.run(
        await restored.prepareChat(
          conversationId: id,
          question: 'three',
          source: _source('b', 'body'),
        ),
        consent: true,
      );
      restored = open();
      await restored.ensureLoaded();
      expect(restored.document.conversations.single.draft, '');
      expect(restored.document.runs.single.modelProfileId, 'other');
      expect(restored.document.runs.single.text, 'answer 1');
      await restored.deleteConversation(id);
      final empty = open();
      await empty.ensureLoaded();
      expect(empty.document.conversations, isEmpty);
      expect(empty.document.runs, isEmpty);
    },
  );

  test(
    'model must still exist both at preparation and at actual submission',
    () async {
      final id = await engine.createConversation();
      await engine.saveDraft(id, 'keep this draft');
      keys.catalog = _catalog(defaultModel: null);
      await expectLater(
        engine.prepareChat(conversationId: id, question: 'q'),
        throwsA(isA<AiFailure>()),
      );
      keys.catalog = _catalog();
      var request = await engine.prepareChat(conversationId: id, question: 'q');
      keys.catalog = _catalog(endpoint: 'https://moved.example.test');
      await expectLater(
        engine.run(request, consent: true),
        throwsA(isA<AiFailure>()),
      );
      expect(provider.sent, isEmpty);
      expect(engine.document.conversations.single.draft, 'keep this draft');
      request = await engine.prepareChat(conversationId: id, question: 'q');
      keys.catalog = _catalog(defaultModel: 'gone');
      await expectLater(
        engine.run(request, consent: true),
        throwsA(isA<AiFailure>()),
      );
      expect(engine.document.runs, isEmpty);
      keys.catalog = _catalog();
      request = await engine.prepareChat(conversationId: id, question: 'q');
      await engine.run(request, consent: true);
      expect(engine.document.conversations.single.modelProfileId, 'main');
      await expectLater(
        engine.run(request, consent: true),
        throwsA(isA<AiFailure>()),
      );
      expect(provider.sent, hasLength(1));
      keys.catalog = _catalog(defaultModel: 'other');
      request = await engine.prepareChat(conversationId: id, question: 'next');
      expect(request.configuration.modelProfileId, 'main');
      expect(engine.requiresConsent(request), isTrue);
    },
  );
  test(
    'a manual switch keeps only the last six matching turns and cancels a pending send',
    () async {
      final id = await engine.createConversation(records: {'a': 'A', 'b': 'B'});
      final a = _source('a', 'current');
      final b = _source('b', 'body');
      Future<AiPreparedRequest> prepare(
        String question, {
        bool edited = false,
      }) => engine.prepareChat(
        conversationId: id,
        sources: [edited ? _source('a', 'edited') : a, b],
        question: question,
      );
      final other = engine.catalog.resolve(
        AiRunKind.chat,
        serviceId: 's',
        modelProfileId: 'other',
      );
      for (var i = 0; i < 8; i++) {
        await engine.run(
          await prepare('turn $i', edited: i == 4),
          consent: true,
        );
      }
      final stale = await prepare('unsent');
      final previousTarget = stale.configuration.chatDestination;
      final draft = engine.saveDraft(id, 'pending draft');
      await engine.configureConversation(
        id,
        records: {'b': 'B', 'a': 'A'},
        serviceId: other.serviceId,
        modelProfileId: other.modelProfileId,
        selectedModel: other,
      );
      await draft;
      await expectLater(
        engine.run(stale, consent: true),
        throwsA(isA<AiFailure>()),
      );
      expect(provider.sent, hasLength(8));
      final chat = engine.document.conversations.single;
      expect(chat.recordIds, ['a', 'b']);
      expect(chat.draft, 'pending draft');
      expect(chat.sentTarget, previousTarget);
      final next = await prepare('follow up');
      expect(next.conversationId, id);
      expect(next.configuration.modelProfileId, 'other');
      expect(next.historyCount, 6);
      expect(next.omittedHistoryCount, 2);
      expect(
        next.messages.where((m) => m.role == 'assistant').map((m) => m.content),
        [
          'answer 2',
          'answer 3',
          'answer 4',
          'answer 6',
          'answer 7',
          'answer 8',
        ],
      );
      await engine.run(next, consent: true);
      final reopened = open();
      await reopened.ensureLoaded();
      final continued = await reopened.prepareChat(
        conversationId: id,
        sources: [a, b],
        question: 'again',
      );
      expect(continued.historyCount, 6);
      expect(continued.preview, isNot(contains('turn 1')));
      expect(continued.preview, contains('follow up'));
      expect((await prepare('edited', edited: true)).historyCount, 1);
      final fresh = await reopened.createConversation(
        records: chat.records,
        serviceId: 's',
        modelProfileId: 'other',
      );
      final empty = await reopened.prepareChat(
        conversationId: fresh,
        sources: [a, b],
        question: 'different topic',
      );
      expect(empty.historyCount, 0);
      expect(empty.preview, isNot(contains('follow up')));
    },
  );

  test(
    'following a default cannot transfer history to a later replacement',
    () async {
      final id = await engine.createConversation(
        serviceId: 's',
        modelProfileId: 'other',
      );
      await engine.run(
        await engine.prepareChat(conversationId: id, question: 'private'),
        consent: true,
      );
      final displayed = engine.catalog.resolve(AiRunKind.chat);
      await engine.configureConversation(id, selectedModel: displayed);
      expect(
        (await engine.prepareChat(
          conversationId: id,
          question: 'next',
        )).historyCount,
        1,
      );
      keys.catalog = _catalog(endpoint: 'https://moved.example.test');
      await expectLater(
        engine.prepareChat(
          conversationId: id,
          question: 'next',
          displayedTarget: displayed,
        ),
        throwsA(isA<AiFailure>()),
      );
      final replacement = engine.catalog.resolve(AiRunKind.chat);
      final fresh = await engine.prepareChat(
        conversationId: id,
        question: 'next',
        displayedTarget: replacement,
      );
      expect(fresh.forkedFrom, id);
      expect(fresh.historyCount, 0);
      expect(fresh.preview, isNot(contains('private')));
      expect(provider.sent, hasLength(1));
    },
  );

  test(
    'changing the saved endpoint cannot send past turns to a new recipient',
    () async {
      final id = await engine.createConversation();
      await engine.saveDraft(id, 'unrelated unsent draft');
      await engine.run(
        await engine.prepareChat(conversationId: id, question: 'sent question'),
        consent: true,
      );
      expect(
        engine.document.conversations.single.draft,
        'unrelated unsent draft',
      );
      keys.catalog = _catalog(endpoint: 'https://other.example.test');
      final reopened = open();
      await reopened.ensureLoaded();
      await expectLater(
        reopened.prepareChat(conversationId: id, question: 'continue'),
        throwsA(isA<AiFailure>()),
      );
      final fresh = await reopened.createConversation();
      final preview = await reopened.prepareChat(
        conversationId: fresh,
        question: 'new topic',
      );
      expect(preview.historyCount, 0);
      expect(preview.preview, isNot(contains('sent question')));
      expect(reopened.requiresConsent(preview), isTrue);
      expect(provider.sent, hasLength(1));
    },
  );

  test(
    'stale writer cannot overwrite a newer chat or send before saving intent',
    () async {
      final id = await engine.createConversation();
      final stale = open();
      await stale.ensureLoaded();
      await engine.saveDraft(id, 'latest');
      final request = await stale.prepareChat(
        conversationId: id,
        question: 'stale',
      );
      await stale.run(request, consent: true);
      expect(provider.sent, isEmpty);
      expect(stale.saveError, isNotNull);
      await expectLater(
        stale.saveDraft(id, 'lost update'),
        throwsA(isA<AiFailure>()),
      );
      final restored = open();
      await restored.ensureLoaded();
      expect(restored.document.conversations.single.draft, 'latest');
      expect(restored.document.runs, isEmpty);
    },
  );

  test(
    'private directory protection is applied before the first write',
    () async {
      var protected = false;
      final store = AppChatDocumentStore(
        () async => support,
        prepareDirectory: (path) async {
          expect(await Directory(path).exists(), isTrue);
          if (!protected) {
            throw const FileSystemException('exclusion unavailable');
          }
        },
      );
      final document = await AppChatDocumentStore(
        () async => support,
      ).read(AiSessionEngine.chatWorkspaceId);
      await expectLater(
        store.read(document.sessionId),
        throwsA(isA<FileSystemException>()),
      );
      protected = true;
      await store.read(document.sessionId);
      protected = false;
      await expectLater(
        store.save(document),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        await File(
          '${support.path}/momentai_chat/${FileAiDocumentStore.fileName}',
        ).exists(),
        isFalse,
      );
    },
  );

  test(
    'a record v2 document without chat metadata remains readable and roundtrips',
    () {
      final now = DateTime.utc(2026).toIso8601String();
      final data = {
        'schemaVersion': 2,
        'sessionId': 'old-id',
        'runs': [],
        'consentGrants': [],
        'conversations': [
          {
            'id': 'old-chat',
            'title': 'Interview',
            'createdAt': now,
            'updatedAt': now,
          },
        ],
      };
      final doc = AiDocument.fromMap(data, 'old-id');
      expect(doc.conversations.single.draft, '');
      expect(jsonDecode(jsonEncode(doc.toMap())), data);
    },
  );
}

AiSourceSnapshot _source(String id, String body) => AiSourceSnapshot(
  sessionId: id,
  text: body,
  title: 'Title $id',
  textLayer: 'transcript',
  hasGaps: false,
);

AiCredentialCatalog _catalog({
  String? defaultModel = 'main',
  String endpoint = 'https://example.test',
}) => AiCredentialCatalog(
  services: [
    AiServiceCredentials(
      AiServiceProfile(
        id: 's',
        name: 'Service',
        apiKind: AiApiKind.openAiCompatible,
        baseUrl: endpoint,
        models: [
          for (final id in ['main', 'other'])
            AiModelProfile(id: id, name: id, modelId: id),
        ],
      ),
      'fixture-api-key',
    ),
  ],
  defaultChatServiceId: 's',
  defaultChatModelId: defaultModel,
);

class _Catalog implements AiCredentialStore {
  AiCredentialCatalog catalog = _catalog();
  @override
  Future<AiCredentialCatalog> read() async => catalog;
  @override
  Future<void> save(AiCredentialCatalog value) async => catalog = value;
  @override
  Future<void> delete() async => catalog = AiCredentialCatalog.empty();
}

class _Provider implements AiProvider {
  final List<List<AiMessage>> sent = [];
  String? answer;
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) async* {
    sent.add(messages);
    yield AiStreamEvent(
      text: answer ?? 'answer ${sent.length}',
      finished: true,
    );
  }
}
