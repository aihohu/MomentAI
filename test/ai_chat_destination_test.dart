import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_ports.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/core/session/session_repository.dart';
import 'package:momentai/domain/audio/playback_snapshot.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/app_coordinator.dart';
import 'package:momentai/product/pages/ai_hub_page.dart';
import 'package:momentai/product/pages/session_ai_page.dart'
    show AiChatTurn, SessionAiSummaryPane;
import 'package:momentai/product/pages/session_detail_page.dart';
import 'package:momentai/product/product_formatters.dart';
import 'package:momentai/product/session_ai_source.dart';

const recordId = 'audit-record';
const transcript = '合成访谈，茶叶包装采用米白色。';
final record = SessionSummary.fromMap({
  'sessionId': recordId,
  'title': '合成访谈',
  'directory': '/synthetic',
  'state': 'completed',
  'durationMs': 1000,
  'durationSamples': 16000,
  'transcriptCount': 1,
});

class _Records implements SessionRepository {
  @override
  Future<SessionSummary> getSession(String id) async {
    expect(id, recordId);
    return record;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Coordinator extends ChangeNotifier implements AppCoordinator {
  @override
  final sessionRepository = _Records();
  @override
  List<SessionSummary> get sessions => [record];
  @override
  bool get hasActiveCapture => false;
  @override
  bool get isBusy => false;
  @override
  bool get isModelOperationActive => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Gateway implements SessionExperienceGateway {
  @override
  Stream<PlaybackSnapshot> get playbackEvents => const Stream.empty();
  @override
  Future<PlaybackSoundSettings> getPlaybackSound() async =>
      const PlaybackSoundSettings();
  @override
  TranscriptionPhase transcriptionPhase(String id) => TranscriptionPhase.idle;
  @override
  bool isTranscriptionFinishing(String id) => false;
  @override
  PostTranscriptionRun? postRun(String id) => null;
  @override
  Future<List<TimelineItem>> timeline(String directory) async => [
    TimelineItem.fromMap({
      'kind': 'transcript',
      'segmentId': 's1',
      'sampleOffset': 0,
      'endSample': 16000,
      'text': transcript,
    }),
  ];
  @override
  Future<FullTextRefinementSnapshot> fullTextRefinement(
    String directory,
  ) async => const FullTextRefinementSnapshot.unavailable();
  @override
  Future<SpeakerDiarizationSnapshot> speakerDiarization(
    String directory,
  ) async => const SpeakerDiarizationSnapshot.unavailable();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Documents implements AiDocumentStore {
  AiDocument? doc;
  VoidCallback? onRunning;
  @override
  Future<AiDocument> read(String sessionId) async =>
      doc ?? AiDocument(sessionId, const []);
  @override
  Future<void> save(AiDocument value) async {
    if (value.runs.lastOrNull?.status == AiRunStatus.running) onRunning?.call();
    doc = AiDocument.fromMap(
      jsonDecode(jsonEncode(value.toMap())),
      value.sessionId,
    );
  }
}

class _Credentials implements AiCredentialStore {
  AiCredentialCatalog catalog = profiles();
  void removeA() {
    catalog = AiCredentialCatalog(
      services: catalog.services.where((s) => s.service.id == 'service-B'),
      defaultChatServiceId: 'service-B',
      defaultChatModelId: 'model-B',
      defaultSummaryServiceId: 'service-B',
      defaultSummaryModelId: 'model-B',
      remoteProcessingConsentVersion: catalog.remoteProcessingConsentVersion,
    );
  }

  static AiCredentialCatalog profiles({String? address, String? wireModel}) =>
      AiCredentialCatalog(
        services: [
          for (final letter in ['A', 'B'])
            AiServiceCredentials(
              AiServiceProfile(
                id: 'service-$letter',
                name: 'Service $letter',
                apiKind: AiApiKind.openAiCompatible,
                baseUrl:
                    address ??
                    'https://${letter.toLowerCase()}.example.test/v1',
                models: [
                  AiModelProfile(
                    id: 'model-$letter',
                    name: 'Model $letter',
                    modelId: wireModel ?? 'model-$letter',
                  ),
                ],
              ),
              'dummy-for-test',
            ),
        ],
        defaultChatServiceId: 'service-A',
        defaultChatModelId: 'model-A',
      );
  @override
  Future<AiCredentialCatalog> read() async => catalog;
  @override
  Future<void> save(AiCredentialCatalog value) async => catalog = value;
  @override
  Future<void> delete() async => catalog = AiCredentialCatalog.empty();
}

class _FakeProvider implements AiProvider {
  final targets = <String>[];
  final models = <String>[];
  bool failNext = false;
  final bodies = <List<AiMessage>>[];
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) async* {
    cancellation.check();
    final target = credentials.configuration.endpoint.host;
    targets.add(target);
    bodies.add(List.unmodifiable(messages));
    models.add(credentials.configuration.model);
    if (failNext) {
      failNext = false;
      throw const AiFailure('offline');
    }
    final answer = 'answer-$target-${bodies.length}';
    yield AiStreamEvent(text: answer);
    yield const AiStreamEvent(finished: true);
  }

  List<String> history(int index) {
    final messages = bodies[index];
    expect(messages.first.role, 'system');
    expect(messages[1].role, 'user');
    expect(messages[1].content, contains(transcript));
    expect(
      messages.map((m) => m.content).join(),
      isNot(contains('Unselected')),
    );
    return messages
        .sublist(2, messages.length - 1)
        .map((m) => '${m.role}=${m.content}')
        .toList();
  }
}

Finder key(String id) => find.byKey(ValueKey(id));

class _Fixture {
  final WidgetTester tester;
  final bool previous;
  Finder get input => key(previous ? 'ai-question' : 'ai-hub-input');
  Finder get send => key(previous ? 'ai-generate' : 'ai-hub-send');
  String get draft => tester.widget<TextField>(input).controller!.text;
  _Documents get store => previous ? legacy : chat;
  _Fixture(this.tester, this.previous) {
    setApplicationLanguage('zh');
    addTearDown(() => setApplicationLanguage('zh'));
    addTearDown(coordinator.dispose);
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }
  final coordinator = _Coordinator();
  final gateway = _Gateway();
  final provider = _FakeProvider();
  final legacy = _Documents();
  final chat = _Documents();
  final credentials = _Credentials();
  late final services = AiServices(
    credentials: credentials,
    provider: provider,
    documentStore: (_) => legacy,
    chatDocumentStore: chat,
  );
  Future<AiSourceSnapshot> source(String id) => loadSessionAiSource(
    sessionId: id,
    coordinator: coordinator,
    gateway: gateway,
  );
  Future<void> show(Widget widget) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: applicationLocale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: widget,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> tap(Finder target) async {
    expect(target, findsOneWidget);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> openLegacy() async {
    final initial = await source(recordId);
    legacy.doc = AiDocument.fromMap({
      'schemaVersion': 1,
      'sessionId': recordId,
      'runs': [
        {
          'id': 'earlier',
          'kind': 'chat',
          'status': 'complete',
          'question': 'schema-one-question',
          'text': 'schema-one-answer',
          'textLayer': initial.textLayer,
          'sourceFingerprint': initial.fingerprintWithLabels(
            title: initial.title,
            textLayer: initial.textLayer,
          ),
          'hasGaps': false,
          'model': 'model-A',
          'endpoint': 'https://a.example.test/v1/chat/completions',
          'createdAt': DateTime.utc(2026, 1, 1).toIso8601String(),
        },
      ],
    }, recordId);

    await openHistory();
    expect(find.text('schema-one-question'), findsOneWidget);
  }

  Future<void> openHistory() async {
    await show(
      ProductSessionDetailPage(
        session: record,
        coordinator: coordinator,
        gateway: gateway,
        aiServices: services,
        onAskAi: (_) async => fail('Normal Ask AI callback must not be used'),
      ),
    );
    await tap(key('product-session-actions'));
    await tap(find.text(l10n.recordPreviousChats));
    expect(key('session-ai-page'), findsOneWidget);
    expect(find.byType(AiHubPage), findsNothing);
  }

  Future<void> open() async {
    if (previous) {
      await openLegacy();
    } else {
      await show(
        AiHubPage(
          services: services,
          recordings: [
            record,
            SessionSummary.fromMap({
              'sessionId': 'excluded',
              'title': 'Unselected',
              'state': 'completed',
            }),
          ],
          initialRecords: [record],
          loadSource: source,
        ),
      );
    }
  }

  Future<void> submit(String question, {bool cancel = false}) async {
    await tester.enterText(input, question);
    await tester.pump();
    if (previous && !credentials.catalog.hasRemoteProcessingConsent) {
      // The indeterminate indicator runs until the first-use sheet closes.
      await tester.tap(send);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(provider.bodies, isEmpty);
      final action = key(cancel ? 'ai-cancel-consent' : 'ai-confirm-send');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
    } else {
      await tap(send);
    }
    expect(key('ai-confirm-send'), findsNothing);
  }

  Future<void> switchService([String choice = 'B']) async {
    await tap(key(previous ? 'ai-chat-model-menu' : 'ai-hub-model'));
    final label = 'Service $choice · Model $choice';
    await tap(
      previous
          ? find.text(label)
          : find.widgetWithText(CheckedPopupMenuItem<Object>, label),
    );
  }

  Future<void> reopen(String id) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    if (previous) {
      await openHistory();
    } else {
      await open();
      await tap(key('ai-hub-history'));
      await tap(key('ai-history-$id'));
    }
  }

  Future<void> reopenUnboundWorkspace() async {
    await submit('Old');
    final stored =
        jsonDecode(jsonEncode(chat.doc!.toMap())) as Map<String, dynamic>;
    final entry = (stored['conversations'] as List).single as Map;
    entry.remove('sentTarget');
    chat.doc = AiDocument.fromMap(stored, aiChatWorkspaceId);
    await reopen(entry['id'] as String);
    expect(find.text('Old'), findsOneWidget);
  }

  Future<void> visitSettings(String picker) async {
    await tap(key(picker));
    await tap(key('ai-open-settings'));
    expect(key('ai-settings-scroll'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }
}

void main() {
  for (final legacy in [true, false]) {
    testWidgets(
      'Generated title stays current across languages (legacy: $legacy)',
      (tester) async {
        final f = _Fixture(tester, true);
        final started = DateTime(2026, 9, 22, 9, 15);
        final zh = l10n;
        final original = defaultSessionTitle(started);
        final result = await f.source(recordId);
        final input = result.withTitle(original);
        f.legacy.doc = AiDocument(recordId, [
          AiRun(
            id: 'generated-summary',
            kind: AiRunKind.summary,
            status: AiRunStatus.complete,
            question: '',
            text:
                '## ${zh.aiSuggestedRecordingTitle}\n${result.title}\n'
                '## ${zh.keyTakeaway}\nKey takeaway\n'
                '## ${zh.overview}\nOverview\n'
                '## ${zh.keyPoints419}\n- Key point\n'
                '## ${zh.conclusions420}\n- Conclusion',
            sourceFingerprint: legacy
                ? input.fingerprintWithLabels(
                    title: original,
                    textLayer: input.textLayer,
                  )
                : input.fingerprint,
            textLayer: input.textLayer,
            hasGaps: false,
            model: 'demo',
            endpoint: '',
            createdAt: started,
          ),
        ]);
        setApplicationLanguage('en');
        expect(defaultSessionTitle(started), isNot(original));
        expect(defaultSessionTitle(started, strings: zh), original);
        final current = await f.source(recordId);
        Widget screen(AiSourceSnapshot source) => Scaffold(
          body: SingleChildScrollView(
            child: SessionAiSummaryPane(
              sessionId: recordId,
              services: f.services,
              store: f.legacy,
              loadSource: () async => source,
              recordingStartedAt: started,
              sourceVersion: source.fingerprint,
            ),
          ),
        );
        await f.show(screen(current));
        expect(key('ai-summary-structured'), findsOneWidget);
        final stale = find.text(l10n.theRecordingTextOrSpeakersHaveChanged);
        expect(stale, findsNothing);
        await f.show(screen(current.withTitle('Manual rename')));
        expect(stale, findsOneWidget);
        expect(f.provider.targets, isEmpty);
      },
    );
  }

  testWidgets(
    'schema 1 questions remain local and cancelling leaves no extra conversation',
    (tester) async {
      final f = _Fixture(tester, true);
      await f.open();
      await f.submit('First', cancel: true);
      expect(f.provider.bodies, isEmpty);
      expect(f.draft, 'First');
      expect(f.legacy.doc!.conversations, hasLength(1));
      await f.submit('First');
      expect(f.provider.history(0), isEmpty);
      expect(f.legacy.doc!.conversations, hasLength(2));
      expect(f.legacy.doc!.runs.first.conversationId, 'legacy-conversation');
      await f.tap(key('ai-chat-history'));
      await f.tap(find.text(l10n.previousConversation));
      expect(find.text('schema-one-question'), findsOneWidget);
      expect(find.text('schema-one-answer'), findsOneWidget);
    },
  );

  testWidgets(
    'unbound workspace history is read locally and never relabelled',
    (tester) async {
      final f = _Fixture(tester, false);
      await f.open();
      await f.reopenUnboundWorkspace();
      await f.submit('New');
      await f.submit('Next');
      expect(f.provider.history(1), isEmpty);
      expect(f.provider.history(2), [
        'user=New',
        'assistant=answer-a.example.test-2',
      ]);
      expect(f.chat.doc!.conversations, hasLength(2));
      expect(f.chat.doc!.conversations.first.sentTarget, isNull);
      expect(f.chat.doc!.conversations.last.recordIds, [recordId]);
    },
  );

  testWidgets(
    'record chats keep separate drafts when switching conversations and models',
    (tester) async {
      final f = _Fixture(tester, true);
      await f.open();
      await f.submit('Original chat');
      final first = f.store.doc!.runs.last.conversationId!;
      await f.switchService();
      await tester.enterText(f.input, 'Draft for B');
      await f.tap(key('ai-chat-model-menu'));
      await f.tap(key('ai-new-chat'));
      final second = f.store.doc!.conversations.last.id;
      expect(second, isNot(first));
      expect(f.draft, isEmpty);
      await tester.enterText(f.input, 'Draft for A');
      await f.tap(key('ai-chat-history'));
      await f.tap(key('ai-conversation-$first'));
      expect(find.text('Model B'), findsOneWidget);
      expect(f.draft, 'Draft for B');
      await f.tap(f.send);
      expect(f.provider.targets.last, 'b.example.test');
      expect(f.provider.bodies.last.last.content, 'Draft for B');
      await f.tap(key('ai-chat-history'));
      await f.tap(key('ai-conversation-$second'));
      expect(f.draft, 'Draft for A');
      await f.tap(f.send);
      expect(f.provider.targets.last, 'a.example.test');
      expect(f.provider.history(2), isEmpty);
      expect(f.provider.bodies.last.last.content, 'Draft for A');
    },
  );

  for (final reopen in [true, false]) {
    testWidgets(
      'record history never falls back to the default after a pinned model is removed (reopen: $reopen)',
      (tester) async {
        final f = _Fixture(tester, true);
        await f.open();
        await f.submit('A-only');
        expect(f.legacy.doc!.conversations.last.serviceId, 'service-A');
        f.credentials.removeA();
        if (reopen) {
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
          await f.openHistory();
        } else {
          await f.visitSettings('ai-chat-model-menu');
        }
        expect(find.text('A-only'), findsOneWidget);
        expect(find.text('Model B'), findsNothing);
        await tester.enterText(f.input, 'Pending question');
        await tester.pump();
        await f.tap(f.send);
        await f.tap(f.send);
        expect(f.provider.targets, ['a.example.test']);
        expect(f.draft, 'Pending question');
        await f.visitSettings('ai-chat-model-menu');
        expect(find.text('Model B'), findsNothing);
        await f.tap(f.send);
        expect(f.provider.targets, ['a.example.test']);
        expect(f.draft, 'Pending question');
        await f.switchService();
        expect(find.text('Model B'), findsOneWidget);
        expect(f.provider.targets, ['a.example.test']);
        await f.tap(f.send);
        expect(f.provider.targets, ['a.example.test', 'b.example.test']);
        expect(f.provider.history(1), [
          'user=A-only',
          'assistant=answer-a.example.test-1',
        ]);
        expect(
          f.provider.bodies.last.last.content,
          contains('Pending question'),
        );
      },
    );
  }

  testWidgets(
    'a removed summary choice stays unselected when returning from settings',
    (tester) async {
      final f = _Fixture(tester, true);
      await f.show(
        Scaffold(
          body: SingleChildScrollView(
            child: SessionAiSummaryPane(
              sessionId: recordId,
              services: f.services,
              store: f.legacy,
              loadSource: () => f.source(recordId),
            ),
          ),
        ),
      );
      const picker = 'ai-summary-model-picker';
      await f.tap(key(picker));
      await f.tap(key('summary-choice-model-A'));
      expect(find.text('Service A · Model A'), findsOneWidget);
      f.credentials.removeA();
      await f.tap(f.send);
      expect(f.provider.targets, isEmpty);
      expect(f.send, findsNothing);
      await f.visitSettings(picker);
      expect(f.send, findsNothing);
      expect(find.text('Service B · Model B'), findsNothing);
      await f.tap(key(picker));
      await f.tap(key('summary-choice-model-B'));
      await f.tap(f.send);
      expect(f.provider.targets, ['b.example.test']);
      expect(f.provider.bodies.single[1].content, contains(transcript));
    },
  );

  for (final previous in [true, false]) {
    final page = previous ? 'record history' : 'linked chat';
    testWidgets(
      '$page never forwards unbound legacy turns even after explicitly selecting a model',
      (tester) async {
        final f = _Fixture(tester, previous);
        await f.open();
        if (!previous) await f.reopenUnboundWorkspace();
        final old = f.store.doc!.conversations.single;
        expect(old.sentTarget, isNull);
        await f.switchService();
        expect(f.store.doc!.conversations.single.sentTarget, isNull);
        await f.submit('New');
        expect(f.provider.targets.last, 'b.example.test');
        expect(f.provider.history(f.provider.targets.length - 1), isEmpty);
        expect(f.store.doc!.runs.last.conversationId, isNot(old.id));
      },
    );

    testWidgets(
      '$page reopens with the last selected model and keeps mixed turns when switching back',
      (tester) async {
        final f = _Fixture(tester, previous);
        await f.open();
        await f.submit('A-first');
        final id = f.store.doc!.runs.last.conversationId!;
        await f.switchService();
        await f.reopen(id);
        expect(find.text('Model B'), findsOneWidget);
        expect(find.text('A-first'), findsOneWidget);
        expect(f.provider.bodies, hasLength(1));
        await f.submit('B-first');
        await f.reopen(id);
        expect(find.text('Model B'), findsOneWidget);
        expect(find.text('A-first'), findsOneWidget);
        expect(find.text('B-first'), findsOneWidget);
        await f.submit('B-second');
        expect(f.provider.history(2), [
          'user=A-first',
          'assistant=answer-a.example.test-1',
          'user=B-first',
          'assistant=answer-b.example.test-2',
        ]);
        await f.switchService('A');
        expect(f.provider.bodies, hasLength(3));
        await f.submit('A-second');
        expect(f.provider.history(3), [
          ...f.provider.history(2),
          'user=B-second',
          'assistant=answer-b.example.test-3',
        ]);
        expect(f.provider.models, ['model-A', 'model-B', 'model-B', 'model-A']);
        final turns = f.store.doc!.runs.where((r) => r.conversationId == id);
        expect(turns.map((r) => r.modelProfileId), f.provider.models);
        expect(
          turns.map((r) => Uri.parse(r.endpoint).host),
          f.provider.targets,
        );
        expect(turns.map((r) => r.model), [
          'Model A',
          'Model B',
          'Model B',
          'Model A',
        ]);
      },
    );

    testWidgets(
      '$page keeps verified turns across languages without rewriting earlier messages',
      (tester) async {
        final f = _Fixture(tester, previous);
        await f.open();
        await f.submit('zh-first');
        await f.submit('zh-second');
        final zh = await f.source(recordId);
        final stored =
            jsonDecode(jsonEncode(f.store.doc!.toMap()))
                as Map<String, dynamic>;
        final turns = (stored['runs'] as List).cast<Map<String, dynamic>>();
        final earlier = turns.firstWhere(
          (run) => run['question'] == 'zh-first',
        );
        final oldVersion = zh.fingerprintWithLabels(
          title: zh.title,
          textLayer: zh.textLayer,
        );
        earlier['sourceFingerprint'] = oldVersion;
        final id = earlier['conversationId'];
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        f.store.doc = AiDocument.fromMap(stored, f.store.doc!.sessionId);
        setApplicationLanguage('en');
        if (previous) {
          await f.openHistory();
        } else {
          await f.open();
          await f.tap(key('ai-hub-history'));
          await f.tap(key('ai-history-$id'));
        }
        final visible = tester.widgetList<AiChatTurn>(find.byType(AiChatTurn));
        expect(visible, hasLength(2));
        expect(
          visible.map((turn) => turn.sourceChanged),
          everyElement(isFalse),
        );
        await f.submit('en-first');
        expect(f.provider.history(2), [
          'user=zh-first',
          'assistant=answer-a.example.test-1',
          'user=zh-second',
          'assistant=answer-a.example.test-2',
        ]);
        final en = await f.source(recordId);
        expect(zh.fingerprint, en.fingerprint);
        expect(en.textLayer, isNot(zh.textLayer));
        expect(
          f.provider.bodies[2][1].content,
          l10n.theFollowingJsonContainsTheCompleteText(jsonEncode(en.payload)),
        );
        expect(
          f.store.doc!.runs
              .firstWhere((r) => r.question == 'zh-first')
              .sourceFingerprint,
          oldVersion,
        );
        expect(f.store.doc!.runs.last.conversationId, id);
        await f.submit('en-second');
        await f.switchService();
        await f.submit('B-first');
        expect(f.provider.bodies, hasLength(5));
        expect(
          [
            for (var index = 0; index < 5; index++)
              f.provider.history(index).length,
          ],
          [0, 2, 4, 6, 8],
        );
        expect(f.provider.history(3), contains('user=en-first'));
        expect(f.provider.history(4), contains('user=zh-first'));
        expect(f.provider.history(4), contains('user=en-second'));
        expect(f.provider.targets.last, 'b.example.test');
      },
    );
    testWidgets('$page keeps the reading position while picking a model', (
      tester,
    ) async {
      final f = _Fixture(tester, previous);
      await f.open();
      for (var i = 0; i < 9; i++) {
        await f.submit('Question $i');
      }
      final messages = key(previous ? 'ai-content-scroll' : 'ai-hub-messages');
      ScrollPosition position() =>
          tester.widget<ListView>(messages).controller!.position;
      expect(position().maxScrollExtent, greaterThan(150));
      await tester.drag(messages, const Offset(0, 220));
      await tester.pumpAndSettle();
      final offset = position().pixels;
      expect(position().extentAfter, greaterThan(100));
      await f.switchService();
      expect(position().pixels, closeTo(offset, 1));
      expect(f.provider.targets, hasLength(9));
    });

    testWidgets(
      '$page changes service without submitting, clearing the draft or forking the conversation',
      (tester) async {
        final f = _Fixture(tester, previous);
        await f.open();
        await f.submit('A-first');
        await f.submit('A-second');
        final id = f.store.doc!.runs.last.conversationId;
        final count = f.store.doc!.conversations.length;
        await tester.enterText(f.input, 'B-first');
        await f.switchService();
        expect(f.provider.targets, ['a.example.test', 'a.example.test']);
        expect(f.store.doc!.conversations, hasLength(count));
        expect(find.text('A-second'), findsOneWidget);
        expect(f.draft, 'B-first');
        expect(key('ai-confirm-send'), findsNothing);
        expect(key('ai-hub-confirm'), findsNothing);
        await f.tap(f.send);
        await f.submit('B-second');
        expect(f.provider.targets, [
          'a.example.test',
          'a.example.test',
          'b.example.test',
          'b.example.test',
        ]);
        expect(f.provider.history(2), [
          'user=A-first',
          'assistant=answer-a.example.test-1',
          'user=A-second',
          'assistant=answer-a.example.test-2',
        ]);
        expect(f.provider.history(3), [
          ...f.provider.history(2),
          'user=B-first',
          'assistant=answer-b.example.test-3',
        ]);
        expect(f.provider.history(1), [
          'user=A-first',
          'assistant=answer-a.example.test-1',
        ]);
        expect(f.provider.history(0), isEmpty);
        expect(f.provider.bodies.map((m) => m.last.content), [
          'A-first',
          'A-second',
          'B-first',
          'B-second',
        ]);
        final doc = f.store.doc!;
        expect(doc.conversations, hasLength(count));
        expect(doc.runs.where((r) => r.conversationId == id), hasLength(4));
        if (!previous) expect(doc.conversations.last.recordIds, [recordId]);
      },
    );

    for (final (address, switched) in [
      (false, false),
      (false, true),
      (true, false),
      (true, true),
    ]) {
      final change = address ? 'endpoint' : 'wire model';
      final target = switched ? 'B' : 'A';
      testWidgets(
        '$page rechecks an edited $change for $target before sending and starts clean',
        (tester) async {
          final f = _Fixture(tester, previous);
          await f.open();
          await f.submit('A-first');
          if (switched) await f.switchService();
          f.store.onRunning = () {
            f.store.onRunning = null;
            f.credentials.catalog =
                _Credentials.profiles(
                  address: address ? 'https://moved.example.test/v1' : null,
                  wireModel: address ? null : 'changed',
                ).withRemoteProcessingConsent(
                  granted: f.credentials.catalog.hasRemoteProcessingConsent,
                );
          };
          await f.submit('Next');
          expect(f.provider.targets, ['a.example.test']);
          expect(f.draft, 'Next');
          expect(f.store.doc!.runs.last.question, 'A-first');
          expect(find.textContaining(l10n.chatTargetChanged), findsOneWidget);
          if (address) {
            expect(find.textContaining('moved.example.test'), findsOneWidget);
          }
          await f.tap(f.send);
          expect(f.provider.targets, [
            'a.example.test',
            address
                ? 'moved.example.test'
                : '${target.toLowerCase()}.example.test',
          ]);
          expect(f.provider.models.last, address ? 'model-$target' : 'changed');
          expect(f.provider.history(1), isEmpty);
          expect(f.provider.bodies.last.last.content, 'Next');
          expect(
            f.store.doc!.runs.last.conversationId,
            isNot(
              f.store.doc!.runs[f.store.doc!.runs.length - 2].conversationId,
            ),
          );
          if (!previous) {
            expect(f.store.doc!.conversations.last.recordIds, [recordId]);
          }
        },
      );
    }

    testWidgets(
      '$page cannot retry a failed turn on an edited model with the same display name',
      (tester) async {
        final f = _Fixture(tester, previous);
        await f.open();
        await f.submit('First');
        f.provider.failNext = true;
        await f.submit('Failed');
        expect(find.text(l10n.sendAgain), findsOneWidget);
        final id = f.store.doc!.runs.last.conversationId!;
        await f.switchService();
        f.credentials.catalog = _Credentials.profiles(
          wireModel: 'replacement',
        ).withRemoteProcessingConsent(granted: true);
        await f.reopen(id);
        await f.switchService('A');
        expect(find.text('Model A'), findsOneWidget);
        expect(find.text(l10n.sendAgain), findsNothing);
        expect(f.provider.bodies, hasLength(2));
      },
    );

    testWidgets(
      '$page only retries the failed question on its original service and keeps a new draft',
      (tester) async {
        final f = _Fixture(tester, previous);
        await f.open();
        await f.submit('First');
        f.provider.failNext = true;
        await f.submit('Failed');
        expect(f.draft, 'Failed');
        await tester.enterText(f.input, 'Unsent');
        await f.tap(find.text(l10n.sendAgain));
        expect(f.provider.targets, List.filled(3, 'a.example.test'));
        expect(f.provider.history(2), [
          'user=First',
          'assistant=answer-a.example.test-1',
        ]);
        expect(f.provider.bodies.last.last.content, 'Failed');
        expect(f.draft, 'Unsent');
        await f.switchService();
        expect(find.text(l10n.sendAgain), findsNothing);
        expect(f.draft, 'Unsent');
        await f.tap(f.send);
        expect(f.provider.targets.last, 'b.example.test');
        expect(f.provider.history(3), [
          'user=First',
          'assistant=answer-a.example.test-1',
          'user=Failed',
          'assistant=answer-a.example.test-3',
        ]);
        expect(f.provider.bodies.last.last.content, 'Unsent');
      },
    );
  }
}
