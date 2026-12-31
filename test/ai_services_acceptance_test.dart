import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_model_discovery.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_ports.dart';
import 'package:momentai/core/ai/ai_presets.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/capture/capture_gateway.dart';
import 'package:momentai/core/models/local_model_manager.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/core/session/recording_ports.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/core/session/session_repository.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/session/recovery.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/l10n/language_controller.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/pages/usage_details_page.dart';
import 'package:momentai/product/post_recording_ai_preference.dart';
import 'package:momentai/product/product_shell.dart';
import 'package:momentai/product/product_theme.dart';

import 'support/acceptance_render.dart';

final _output = Platform.environment['MOMENT_AI_ACCEPTANCE_OUTPUT'];
Finder _key(String id) => find.byKey(ValueKey(id));
Future<void> _reveal(WidgetTester t, Finder f) async {
  if (f.evaluate().isEmpty) {
    final list = find.byType(ListView).last;
    final scrollable = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    t.state<ScrollableState>(scrollable).position.jumpTo(0);
    await t.pumpAndSettle();
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(f, 145, scrollable: scrollable);
    }
  }
  await t.ensureVisible(f);
}

Future<void> _enter(WidgetTester t, Finder f, String value) async {
  await _reveal(t, f);
  await t.enterText(f, value);
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await _reveal(t, f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Future<void> _pop(WidgetTester t) async {
  await t.binding.handlePopRoute();
  await t.pumpAndSettle();
}

Future<void> _snap(WidgetTester t, int width, String name) async {
  if (_output case final path?) await saveAcceptanceFrame(t, path, width, name);
}

SessionSummary _record(
  String id,
  String name,
  int day,
  int sec, {
  bool imported = false,
  bool textGap = false,
  bool audioGap = false,
  int photos = 0,
  int notes = 0,
  int stars = 0,
}) {
  return SessionSummary.fromMap({
    'sessionId': id,
    'title': name,
    'directory': '/synthetic/$id',
    'state': audioGap ? 'completed_with_gaps' : 'completed',
    'startedAtWall': DateTime(2026, 11, day, 10, 30).toIso8601String(),
    'durationMs': sec * 1000,
    'durationSamples': sec * 16000,
    'isAudioImport': imported,
    'hasTranscriptionGaps': textGap,
    'hasConfirmedGaps': audioGap,
    'transcriptCount': 1,
    'imageCount': photos,
    'thoughtCount': notes,
    'bookmarkCount': stars,
  });
}

class _Repo extends Fake implements SessionRepository {
  final records = [
    _record(
      'r1',
      '周五产品访谈',
      27,
      136,
      textGap: true,
      photos: 2,
      notes: 1,
      stars: 1,
    ),
    _record('r2', '用户访谈 · 第二轮', 26, 1122, imported: true),
    _record('r3', '通勤时的一个想法', 25, 90, notes: 1, stars: 1),
    _record('r4', '英语练习', 24, 312),
    _record('r5', '项目周会', 23, 1925, imported: true),
  ];
  @override
  Future<List<SessionSummary>> listSessions() async => records;
  @override
  Stream<List<SessionSummary>> watchSessions() => const Stream.empty();
  @override
  Future<StorageOverview> storageOverview() async => StorageOverview(
    appUsedBytes: 286 * 1024 * 1024,
    availableBytes: 16 * 1024 * 1024 * 1024,
    totalBytes: 64 * 1024 * 1024 * 1024,
    minimumRequiredBytes: 512 * 1024 * 1024,
    canStartRecording: true,
    sessionCount: records.length,
  );
}

class _Capture extends Fake implements CaptureGateway {
  @override
  Stream<CaptureSnapshot> get events => const Stream.empty();
  @override
  Future<CaptureSnapshot> snapshot() async => CaptureSnapshot.idle();
  @override
  Future<List<RecoveryCandidate>> scanRecovery() async => [];
}

class _System extends Fake implements ProductSystemGateway {
  @override
  Future<ProductSystemOverview> overview() async =>
      ProductSystemOverview.fromMap({
        'modelId': lightweightRealtimeModelId,
        'microphonePermission': 'granted',
        'cameraPermission': 'granted',
      });
}

class _Experience extends Fake implements SessionExperienceGateway {
  @override
  bool isTranscriptionFinishing(String id) => false;
}

class _Bridge extends Fake implements CloudRecordingPort {}

class _LiveModelManager extends LocalModelManager {
  bool missing = false, damaged = false;
  int validations = 0;
  @override
  Future<void> initialize() async {}
  @override
  LocalModelManagerSnapshot get snapshot => LocalModelManagerSnapshot(
    initialized: true,
    activeRealtimeModelId: bilingualRealtimeModelId,
    models: [
      LocalModelInstallState(
        manifest: catalog.firstWhere((m) => m.id == bilingualRealtimeModelId),
        phase: missing
            ? LocalModelInstallPhase.failed
            : LocalModelInstallPhase.active,
      ),
    ],
  );
  @override
  Future<void> activateRealtime(String modelId) async {
    expect(modelId, bilingualRealtimeModelId);
    validations++;
    if (damaged || missing) {
      missing = true;
      notifyListeners();
      throw LocalModelOperationException(l10n.localModelFilesUnavailable);
    }
  }
}

class _Speech extends BailianSettings {
  _Speech() {
    connection = BailianConnection(
      Uri.parse(defaultBailianEndpoint),
      'fixture-only',
    );
  }
  @override
  Future<void> initialize() async {}
}

class _Credentials implements AiCredentialStore {
  _Credentials(this.value);
  AiCredentialCatalog value;
  @override
  Future<AiCredentialCatalog> read() async => value;
  @override
  Future<void> save(AiCredentialCatalog v) async {
    value = v;
  }

  @override
  Future<void> delete() async {
    value = AiCredentialCatalog.empty();
  }
}

class _Doc implements AiDocumentStore {
  AiDocument? saved;
  @override
  Future<AiDocument> read(String id) async => saved ?? AiDocument(id, const []);
  @override
  Future<void> save(AiDocument d) async {
    saved = d;
  }
}

class _Provider implements AiProvider {
  Completer<AiStreamEvent>? pending;
  int calls = 0;
  AiFailure? denial;
  String? lastModel;
  List<String> payload = [];
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials c,
    List<AiMessage> m,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) {
    calls++;
    lastModel = c.configuration.model;
    payload = [for (final message in m) message.content];
    if (denial != null) return Stream.error(denial!);
    if (pending != null) return pending!.future.asStream();
    return Stream.fromIterable(const [
      AiStreamEvent(text: '已收到测试问题'),
      AiStreamEvent(finished: true),
    ]);
  }
}

class _LocalReport extends AiModelDiscovery {
  int reads = 0;
  @override
  Future<AiModelCapabilities?> describeNative({
    required AiRegionPolicy policy,
    required String presetId,
    required AiApiKind apiKind,
    required String baseUrl,
    required String apiKey,
    required String model,
    required AiCancellation cancellation,
  }) async {
    reads++;
    expect((presetId, model), ('ollama', 'demo-vision-chat'));
    return AiModelCapabilities.fromNative(presetId, {
      'capabilities': ['completion', 'vision'],
    }, model);
  }
}

class _AutomaticPreference extends PostRecordingAiPreference {
  @override
  bool automatic = false;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> setAutomatic(bool value) async {
    automatic = value;
    notifyListeners();
  }
}

class _PostLanguage extends PostLanguagePreference {
  @override
  Future<PostLanguage> read() async => value;

  @override
  Future<void> write(PostLanguage language) async {
    value = language;
    notifyListeners();
  }
}

class _Fixture {
  _Fixture({
    bool savedOpenAi = false,
    bool disabled = false,
    AiModelDiscovery? discovery,
    bool withEmbedding = false,
  }) {
    AiServiceCredentials service(
      String id,
      String name,
      String url,
      List<(String, String, String)> models, {
      String key = 'fixture-only',
    }) => AiServiceCredentials(
      AiServiceProfile(
        id: id,
        presetId: id,
        name: name,
        apiKind: AiApiKind.openAiCompatible,
        baseUrl: url,
        models: [
          for (final m in models)
            AiModelProfile(
              id: m.$1,
              name: m.$2,
              modelId: m.$3,
              evidence: m.$1 != 'vector'
                  ? null
                  : AiCapabilityEvidence(
                      id,
                      AiApiKind.openAiCompatible,
                      url,
                      m.$3,
                      AiModelCapabilities.embedding,
                    ),
            ),
        ],
      ),
      key,
    );
    creds = _Credentials(
      AiCredentialCatalog(
        services: [
          service('deepseek', 'api.deepseek.com', 'https://api.deepseek.com', [
            ('deep', 'DeepSeek · 工作', 'demo-text-model'),
          ]),
          service(
            'ollama',
            '192.168.1.20:11434',
            'http://192.168.1.20:11434/v1',
            [
              ('qwen', 'Ollama · qwen-demo', 'qwen-demo'),
              ('vision', '图文助手', 'demo-vision-chat'),
              if (withEmbedding) ('vector', '向量样本', 'demo-dense'),
            ],
            key: '',
          ),
          if (savedOpenAi)
            service('openai', '历史连接', 'https://api.openai.com/v1', [
              ('old', '历史模型', 'offline-id'),
            ]),
        ],
        defaultChatServiceId: savedOpenAi ? 'openai' : 'deepseek',
        defaultChatModelId: savedOpenAi ? 'old' : 'deep',
      ),
    );
    services = AiServices(
      credentials: creds,
      modelDiscovery: discovery,
      provider: provider,
      documentStore: (_) => doc,
      chatDocumentStore: doc,
      regionPolicy: AiRegionPolicy(
        disabledPresetIds: disabled ? {'openai'} : {},
      ),
    );
  }
  final repo = _Repo(), provider = _Provider(), doc = _Doc();
  late final _Credentials creds;
  late final AiServices services;
  Future<void> mount(
    WidgetTester t,
    int w, {
    BailianSettings? speech,
    LocalModelManager? manager,
    PostRecordingAiPreference? autoPreference,
    PostLanguagePreference? postPreference,
    Locale locale = const Locale('zh', 'CN'),
    Brightness brightness = Brightness.light,
  }) async {
    t.view.physicalSize = Size(
      w.toDouble(),
      w == 320
          ? 640
          : w == 402
          ? 874
          : 844,
    );
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = w == 320 ? 1.5 : 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetViewInsets);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final previousLocale = applicationLocale;
    setApplicationLocale(locale);
    addTearDown(() => setApplicationLocale(previousLocale));
    final language = LanguageController(systemLocale: () => locale);
    addTearDown(language.dispose);
    final theme = buildProductTheme(brightness: brightness);
    await t.pumpWidget(
      RepaintBoundary(
        key: acceptanceRenderBoundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: _output == null ? theme : acceptanceTheme(theme),
          home: LanguageScope(
            controller: language,
            child: MomentAIProductShell(
              localModelManager: manager,
              postRecordingAiPreference: autoPreference,
              postPreference: postPreference,
              captureGateway: _Capture(),
              sessionRepository: repo,
              sessionExperienceGateway: _Experience(),
              systemGateway: _System(),
              bailian: BailianRecording(_Bridge(), speech ?? _Speech()),
              aiServices: services,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }
}

void main() {
  testWidgets(
    'usage distinguishes orphaned intent from live generation and refreshes without writing history',
    (t) async {
      final f = _Fixture();
      f.repo.records.clear();
      final old = AiRun(
        id: 'old',
        kind: AiRunKind.chat,
        status: AiRunStatus.running,
        question: 'prior',
        text: '',
        sourceFingerprint: '',
        textLayer: '',
        hasGaps: false,
        model: 'old',
        endpoint: 'https://api.deepseek.com',
        createdAt: DateTime(2025),
      );
      f.doc.saved = AiDocument(aiChatWorkspaceId, [old]);
      await t.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: UsageDetailsPage(services: f.services, sessions: f.repo),
        ),
      );
      await t.pumpAndSettle();
      await _tap(t, find.text('DeepSeek'));
      expect(find.text(l10n.interrupted), findsOneWidget);
      expect(f.doc.saved!.runs.single.status, AiRunStatus.running);
      final engine = f.services.createChatEngine();
      addTearDown(engine.dispose);
      await engine.ensureLoaded();
      final id = await engine.createConversation();
      f.provider.pending = Completer<AiStreamEvent>();
      final sending = engine.run(
        await engine.prepareChat(conversationId: id, question: 'live'),
        consent: true,
      );
      await t.pumpAndSettle();
      expect(find.text(l10n.generating), findsOneWidget);
      expect(find.text(l10n.interrupted), findsOneWidget);
      expect(f.doc.saved!.runs.last.status, AiRunStatus.running);
      f.provider.pending!.complete(
        const AiStreamEvent(text: 'done', finished: true, totalTokens: 23),
      );
      await sending;
      await t.pumpAndSettle();
      expect(find.text(l10n.generating), findsNothing);
      expect(find.text(l10n.completed), findsOneWidget);
      expect(find.text(l10n.interrupted), findsOneWidget);
      expect(f.doc.saved!.runs.last.totalTokens, 23);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'switching back from Bailian verifies the previous local ID before disabling cloud',
    (t) async {
      FlutterSecureStorage.setMockInitialValues({});
      final speech = BailianSettings();
      await speech.save(
        useCloud: true,
        updated: BailianConnection(
          Uri.parse(defaultBailianEndpoint),
          'fixture-only',
        ),
      );
      final manager = _LiveModelManager()..damaged = true;
      final f = _Fixture();
      await f.mount(t, 320, speech: speech, manager: manager);
      await _tap(t, find.byType(NavigationDestination).last);
      final option = _key('live-model-$bilingualRealtimeModelId');
      await _tap(t, _key('settings-default-live'));
      await _tap(t, option);
      expect(manager.validations, 1);
      expect(speech.enabled, isTrue);
      expect(t.widget<ListTile>(option).selected, isFalse);
      expect(
        find.descendant(
          of: option,
          matching: find.textContaining(l10n.recordModelRepair),
        ),
        findsOneWidget,
      );
      final restored = BailianSettings();
      await restored.initialize();
      expect(restored.enabled, isTrue);
      await _tap(t, option);
      expect(find.text(l10n.deviceSpeechModels), findsWidgets);
      expect(manager.validations, 1);
      expect(speech.enabled, isTrue);
      manager.missing = manager.damaged = false;
      await _pop(t);
      expect(speech.enabled, isTrue);
      await _tap(t, option);
      expect(manager.validations, 2);
      expect(speech.enabled, isFalse);
      expect(find.byType(BottomSheet), findsNothing);
      expect(f.provider.calls, 0);
    },
  );
  setUpAll(() async {
    if (_output != null) {
      await loadAcceptanceFonts();
    }
  });
  testWidgets(
    'post language sheet keeps the selection on dismissal and applies one tap',
    (t) async {
      final f = _Fixture();
      final preference = _PostLanguage();
      addTearDown(preference.dispose);
      await f.mount(t, 320, postPreference: preference);
      await _tap(t, find.byType(NavigationDestination).last);
      final row = _key('settings-post-language');
      await _tap(t, row);
      expect(t.widget<ListTile>(_key('post-language-auto')).selected, isTrue);
      await _pop(t);
      expect(preference.value, PostLanguage.auto);
      await _tap(t, row);
      await _tap(t, _key('post-language-en'));
      expect(find.byType(BottomSheet), findsNothing);
      expect(
        find.descendant(of: row, matching: find.text(l10n.languageEnglish)),
        findsOneWidget,
      );
      await _tap(t, row);
      expect(t.widget<ListTile>(_key('post-language-en')).selected, isTrue);
      await _pop(t);
      expect(preference.value, PostLanguage.en);
      expect(f.provider.calls, 0);
    },
  );

  testWidgets(
    'large text keeps the default model below its label and the row tappable',
    (t) async {
      final f = _Fixture();
      await f.mount(t, 320);
      await _tap(t, find.byType(NavigationDestination).last);
      final row = _key('settings-default-chat');
      await _reveal(t, row);
      await t.pumpAndSettle();
      final title = find.descendant(
        of: row,
        matching: find.text(l10n.settingsAskAi),
      );
      final value = find.descendant(
        of: row,
        matching: find.text('DeepSeek · 工作'),
      );
      expect(
        t.getTopLeft(value).dy,
        greaterThanOrEqualTo(t.getBottomLeft(title).dy),
      );
      expect(t.getTopLeft(value).dx, closeTo(t.getTopLeft(title).dx, 0.5));
      expect(t.getSize(row).height, greaterThanOrEqualTo(48));
      await t.tap(value);
      await t.pumpAndSettle();
      expect(
        t.widget<ListTile>(_key('default-choice-deepseek-deep')).selected,
        isTrue,
      );
      await _pop(t);
      expect(f.creds.value.defaultChatModelId, 'deep');
      expect(f.provider.calls, 0);
    },
  );

  testWidgets(
    'AI summary groups the default model and independent automatic processing choice',
    (t) async {
      final f = _Fixture();
      final preference = _AutomaticPreference();
      await f.mount(t, 402, autoPreference: preference);
      await _tap(t, find.byType(NavigationDestination).last);
      expect(_key('settings-recording-ai-auto'), findsNothing);
      await _tap(t, _key('settings-default-summary'));
      await _tap(t, _key('settings-summary-model'));
      await _tap(t, _key('default-choice-ollama-qwen'));
      expect(f.creds.value.defaultSummaryModelId, 'qwen');
      expect(preference.automatic, isFalse);
      expect(
        find.descendant(
          of: _key('settings-summary-model'),
          matching: find.text('Ollama · qwen-demo'),
        ),
        findsOneWidget,
      );
      await _tap(t, _key('settings-recording-ai-auto'));
      expect(preference.automatic, isTrue);
      expect(f.creds.value.defaultSummaryModelId, 'qwen');
      await _pop(t);
      expect(_key('settings-recording-ai-auto'), findsNothing);
      expect(
        find.descendant(
          of: _key('settings-default-summary'),
          matching: find.text('Ollama · qwen-demo'),
        ),
        findsOneWidget,
      );
      expect(f.provider.calls, 0);
    },
  );

  testWidgets('a selected default serves the next ordinary chat on send', (
    t,
  ) async {
    final f = _Fixture();
    await f.mount(t, 390);
    await _tap(t, find.byType(NavigationDestination).last);
    await _tap(t, _key('settings-default-chat'));
    await _tap(t, _key('default-choice-ollama-qwen'));
    await _tap(t, _key('tab-ai'));
    const question = '请帮我整理访谈提纲。';
    await _enter(t, _key('ai-hub-input'), question);
    await _tap(t, _key('ai-hub-send'));
    expect(_key('ai-hub-confirm'), findsNothing);
    expect(f.provider.calls, 1);
    expect(f.provider.lastModel, 'qwen-demo');
    expect(f.provider.payload, [question]);
    expect(find.textContaining('已收到测试问题'), findsWidgets);
    expect(f.creds.value.defaultSummaryModelId, isNull);
  });

  testWidgets(
    'embedding can be managed but cannot test chat or appear in text pickers',
    (t) async {
      final f = _Fixture(withEmbedding: true);
      await f.mount(t, 390);
      Future<void> tap(String k) => _tap(t, _key(k));
      await _tap(t, find.byType(NavigationDestination).last);
      for (final kind in ['chat', 'summary']) {
        await tap('settings-default-$kind');
        if (kind == 'summary') await tap('settings-summary-model');
        expect(_key('default-choice-ollama-qwen'), findsOneWidget);
        expect(_key('default-choice-ollama-vector'), findsNothing);
        await _pop(t);
        if (kind == 'summary') await _pop(t);
      }
      await tap('product-ai-settings');
      await tap('ai-vendor-ollama');
      await tap('ai-model-vector');
      await _reveal(t, _key('model-capability-panel'));
      expect(find.text(l10n.capVector), findsOneWidget);
      await _reveal(t, _key('ai-test-connection'));
      expect(
        t.widget<ButtonStyleButton>(_key('ai-test-connection')).onPressed,
        isNull,
      );
      expect(f.provider.calls, 0);
      await _pop(t);
      await _pop(t);
      await _pop(t);
      await tap('tab-ai');
      await tap('ai-hub-model');
      expect(find.textContaining('Ollama · qwen-demo'), findsWidgets);
      expect(find.textContaining('向量样本'), findsNothing);
    },
  );
  test('old summaries without a live-text gap field remain readable', () {
    final s = SessionSummary.fromMap({
      'state': 'completed_with_gaps',
      'hasConfirmedGaps': true,
    });
    expect(s.hasConfirmedGaps, isTrue);
    expect(s.hasTranscriptionGaps, isFalse);
  });
  for (final w in [402, 390, 320]) {
    testWidgets(
      '$w named Bailian accounts and models keep their own defaults',
      (t) async {
        FlutterSecureStorage.setMockInitialValues({});
        final speech = BailianSettings();
        final shared = BailianAccount(
          'shared',
          '北京共享',
          Uri.parse(defaultBailianEndpoint),
          'shared-key',
          [const BailianSpeechModel('interview', bailianModel, '访谈')],
        );
        await speech.storeAccount(shared);
        final f = _Fixture();
        await f.mount(t, w, speech: speech);
        Future<void> tap(String k) => _tap(t, _key(k));
        await _tap(t, find.byType(NavigationDestination).last);
        await tap('product-ai-settings');
        await tap('ai-vendor-dashscope');
        await tap('add-speech-model');
        await _enter(t, _key('speech-model-alias'), '会议备用');
        await _tap(t, find.text(l10n.save));
        final backup = speech.accounts.first.models.last;
        expect(backup.modelId, bailianParaformerModel);
        expect(backup.name, '会议备用');
        await tap('ai-add-connection');
        await tap('ai-create-speech');
        await _enter(
          t,
          _key('speech-endpoint'),
          'ws-review.cn-beijing.maas.aliyuncs.com',
        );
        await _enter(t, _key('speech-key'), 'workspace-key');
        await _enter(t, _key('speech-account-alias'), '工作空间');
        await _enter(t, _key('speech-model-alias'), '访谈');
        await _tap(t, find.text(l10n.save));
        expect(speech.accounts.length, 2);
        final office = speech.accounts.last;
        expect(office.key, 'workspace-key');
        expect(speech.connection!.key, 'shared-key');
        await _pop(t);
        await _pop(t);
        await tap('settings-default-live');
        final choice = _key('live-model-shared-${backup.id}');
        await _reveal(t, choice);
        expect(
          _key('live-model-${office.id}-suggested-$bailianParaformerModel'),
          findsNothing,
        );
        await _snap(t, w, 'named-live-choices');
        await _tap(t, choice);
        await tap('live-language-fr');
        expect(speech.connection!.displayName, '会议备用');
        expect(speech.connection!.language, BailianLanguage.fr);
        expect(find.byType(BottomSheet), findsOneWidget);
        final selected = _key('live-model-bailian');
        expect(t.widget<ListTile>(selected).selected, isTrue);
        for (final label in [
          '会议备用',
          l10n.speechLanguageFr,
          l10n.liveMixedHint,
        ]) {
          expect(
            find.descendant(of: selected, matching: find.text(label)),
            findsOneWidget,
          );
        }
        await _snap(t, w, 'named-live-selected');
        await _pop(t);
        expect(
          find.text('北京共享 · 会议备用 · ${l10n.speechLanguageFr}'),
          findsOneWidget,
        );
        expect(speech.connection!.key, 'shared-key');
        await tap('product-ai-settings');
        await tap('ai-vendor-dashscope');
        await tap('speech-member-interview');
        await _enter(t, _key('speech-model-alias'), '产品访谈');
        await _tap(t, find.text(l10n.save));
        await tap('speech-member-interview');
        await tap('speech-model-actions');
        await _tap(t, find.text(l10n.deleteModel));
        await _tap(t, find.text(l10n.cancel));
        expect(speech.accounts.first.models.first.name, '产品访谈');
        await tap('speech-model-actions');
        await _tap(t, find.text(l10n.deleteModel));
        await _tap(t, find.text(l10n.delete353));
        final reopened = BailianSettings();
        await reopened.initialize();
        expect(reopened.accounts.first.models.single.id, backup.id);
        expect(reopened.accounts.last.id, office.id);
        expect(reopened.enabled, isTrue);
        expect(reopened.connection!.profileId, backup.id);
        expect(reopened.connection!.language, BailianLanguage.fr);
        expect(f.provider.calls, 0);
      },
    );
    testWidgets(
      '$w model capabilities from settings through save and filtering',
      (t) async {
        final discovery = _LocalReport();
        final f = _Fixture(discovery: discovery);
        await f.mount(t, w);
        Future<void> tap(String k) => _tap(t, _key(k));
        await _tap(t, find.byType(NavigationDestination).last);
        await tap('product-ai-settings');
        await tap('ai-vendor-ollama');
        await tap('ai-model-vision');
        await _reveal(t, _key('model-capability-panel'));
        expect(discovery.reads, 0);
        expect(find.text(l10n.capUnknown), findsOneWidget);
        await tap('ai-read-capabilities');
        expect(discovery.reads, 1);
        final layout = _key(w == 320 ? 'cap-stacked' : 'cap-columns');
        expect(layout, findsOneWidget);
        expect(
          find.descendant(of: layout, matching: find.text(l10n.capImage)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: layout, matching: find.text(l10n.capText)),
          findsNWidgets(2),
        );
        expect(find.text(l10n.capTextUse), findsOneWidget);
        await _reveal(t, _key('model-capability-panel'));
        await t.pumpAndSettle();
        await _snap(t, w, 'model-capabilities');
        await tap('ai-save-model');
        final owner = f.creds.value.services
            .firstWhere((e) => e.service.presetId == 'ollama')
            .service;
        expect(
          owner.capabilitiesFor(owner.models.last)?.inputs,
          contains(AiModality.image),
        );
        await tap('model-family-filter');
        await _tap(t, find.text(l10n.capVisualModel));
        expect(_key('ai-model-qwen'), findsNothing);
        await _reveal(t, _key('ai-model-vision'));
        expect(
          find.descendant(
            of: _key('ai-model-vision'),
            matching: find.textContaining(l10n.capVision),
          ),
          findsOneWidget,
        );
        await tap('ai-model-vision');
        await _enter(t, _key('ai-model'), 'another-model');
        await _reveal(t, _key('model-capability-panel'));
        expect(find.text(l10n.capUnknown), findsOneWidget);
        expect(discovery.reads, 1);
        expect(f.provider.calls, 0);
        expect(t.takeException(), isNull);
      },
    );
    testWidgets(
      '$w live transcription explains use cases and saves a single choice',
      (t) async {
        FlutterSecureStorage.setMockInitialValues({});
        final endpoint = Uri.parse(defaultBailianEndpoint);
        final speech = BailianSettings();
        await speech.save(
          useCloud: false,
          updated: BailianConnection(endpoint, 'fixture-only'),
        );
        final fixture = _Fixture();
        if (w == 402) {
          const insets = FakeViewPadding(top: 62, bottom: 34);
          t.view.viewPadding = insets;
          t.view.padding = insets;
          addTearDown(t.view.resetViewPadding);
          addTearDown(t.view.resetPadding);
        }
        final brightness = w == 390 ? Brightness.dark : Brightness.light;
        await fixture.mount(t, w, speech: speech, brightness: brightness);
        final live = _key('settings-default-live');
        final onDevice = _key('live-model-$lightweightRealtimeModelId');
        final cloud = _key('live-model-bailian');
        final fallback = _key('live-auto-fallback');
        final mixed = _key('live-model-$bailianParaformerModel');
        final auto = _key('live-language-auto');
        final cantonese = _key('live-language-yue');
        Finder cloudText(String text) =>
            find.descendant(of: cloud, matching: find.textContaining(text));
        void expectLanguageInLiveSheet(String label) {
          expect(find.byType(BottomSheet), findsOneWidget);
          expect(auto, findsNothing);
          expect(t.widget<ListTile>(cloud).selected, isTrue);
          expect(t.widget<ListTile>(cloud).enabled, isTrue);
          expect(cloudText(l10n.liveMixed), findsOneWidget);
          expect(cloudText(label), findsOneWidget);
          expect(cloudText(l10n.liveMixedHint), findsOneWidget);
          expect(
            t.getTopLeft(cloudText(l10n.liveMixedHint)).dy,
            greaterThan(t.getTopLeft(cloudText(l10n.liveMixed)).dy),
          );
        }

        await _tap(t, find.byType(NavigationDestination).last);
        expect(find.text('实时语言'), findsNothing);
        await _snap(t, w, 'settings');
        await t.tap(live);
        await t.pumpAndSettle();
        expect(t.widget<ListTile>(onDevice).selected, isTrue);
        expect(fallback, findsNothing);
        expect(cantonese, findsNothing);
        expect(find.text(l10n.settingsBundledModel), findsOneWidget);
        expect(cloudText(l10n.liveGeneral), findsOneWidget);
        expect(cloudText(l10n.liveGeneralHint), findsOneWidget);
        expect(find.text(l10n.liveMixed), findsOneWidget);
        expect(find.text(l10n.liveMixedHint), findsOneWidget);
        expect(
          find.descendant(
            of: mixed,
            matching: find.text(l10n.speechLanguageAuto),
          ),
          findsOneWidget,
        );
        expect(find.text(l10n.liveCloudHint), findsOneWidget);
        expect(find.text(bailianModel), findsNothing);
        expect(find.text(bailianParaformerModel), findsNothing);
        expect(_key('live-model-$senseVoiceRefinementModelId'), findsNothing);
        await _snap(t, w, 'picker');
        await _tap(t, find.text(l10n.settingsManageSpeechModels));
        expect(find.text(l10n.modelCenter), findsOneWidget);
        await _pop(t);
        await _reveal(t, onDevice);
        expect(t.widget<ListTile>(onDevice).selected, isTrue);
        await _tap(t, find.byType(CloseButton));
        expect(cloud, findsNothing);
        expect(speech.enabled, isFalse);
        await _tap(t, live);
        await _tap(t, cloud);
        expect(find.byType(BottomSheet), findsNothing);
        expect(
          find.descendant(
            of: live,
            matching: find.text(l10n.liveCloudSelection(l10n.liveGeneral)),
          ),
          findsOneWidget,
        );
        expect(speech.enabled, isTrue);
        expect(speech.connection!.modelId, bailianModel);
        await _tap(t, live);
        await _reveal(t, find.text(l10n.speechAutoFallbackHint));
        await t.pumpAndSettle();
        expect(t.widget<SwitchListTile>(fallback).value, isTrue);
        expect(cantonese, findsNothing);
        expect(
          find.descendant(
            of: fallback,
            matching: find.text(
              OfficialLocalModelCatalog.models
                  .singleWhere((m) => m.id == lightweightRealtimeModelId)
                  .name,
            ),
          ),
          findsOneWidget,
        );
        await _snap(t, w, 'cloud-fallback');
        await _tap(t, fallback);
        expect(speech.autoFallback, isFalse);
        expect(speech.enabled, isTrue);
        expect(find.text(l10n.speechAutoFallbackHint), findsNothing);
        await _tap(t, mixed);
        expect(t.widget<ListTile>(auto).selected, isTrue);
        expect(speech.connection!.modelId, bailianModel);
        expect(speech.selectedAccount!.models, hasLength(1));
        expect(
          t.getBottomLeft(_key('live-language-ru')).dy,
          lessThanOrEqualTo(
            t.view.physicalSize.height / t.view.devicePixelRatio,
          ),
        );
        await _snap(t, w, 'live-language-default');
        await _pop(t);
        expect(t.widget<ListTile>(cloud).selected, isTrue);
        expect(speech.connection!.modelId, bailianModel);
        expect(speech.selectedAccount!.models, hasLength(1));
        await _tap(t, mixed);
        await _tap(t, auto);
        expectLanguageInLiveSheet(l10n.speechLanguageAuto);
        await _snap(t, w, 'live-return-auto');
        await _tap(t, find.byType(CloseButton));
        expect(find.byType(BottomSheet), findsNothing);
        expect(
          find.descendant(
            of: live,
            matching: find.text(
              l10n.liveCloudSelection(
                '${l10n.liveMixed} · ${l10n.speechLanguageAuto}',
              ),
            ),
          ),
          findsOneWidget,
        );
        expect(speech.connection!.modelId, bailianParaformerModel);
        expect(speech.connection!.language, BailianLanguage.auto);
        await _snap(t, w, 'cloud-selected');
        await _tap(t, live);
        await _tap(t, cloud);
        expect(t.widget<ListTile>(auto).selected, isTrue);
        for (final (code, label) in [
          ('zh', l10n.speechLanguageZh),
          ('en', l10n.speechLanguageEn),
          ('ja', l10n.speechLanguageJa),
          ('yue', l10n.speechLanguageYue),
          ('ko', l10n.speechLanguageKo),
          ('de', l10n.speechLanguageDe),
          ('fr', l10n.speechLanguageFr),
          ('ru', l10n.speechLanguageRu),
        ]) {
          final option = _key('live-language-$code');
          await _reveal(t, option);
          await t.pumpAndSettle();
          expect(t.widget<ListTile>(option).selected, isFalse);
          expect(
            find.descendant(of: option, matching: find.text(label)),
            findsOneWidget,
          );
        }
        await _tap(t, cantonese);
        expectLanguageInLiveSheet(l10n.speechLanguageYue);
        expect(speech.connection!.language, BailianLanguage.yue);
        await _snap(t, w, 'live-return-yue');
        await _tap(t, cloud);
        expect(t.widget<ListTile>(cantonese).selected, isTrue);
        await _snap(t, w, 'live-language-yue');
        await _tap(t, find.byType(CloseButton).last);
        expectLanguageInLiveSheet(l10n.speechLanguageYue);
        expect(speech.connection!.language, BailianLanguage.yue);
        await _pop(t);
        await _snap(t, w, 'live-language-saved');
        expect(
          find.descendant(
            of: live,
            matching: find.textContaining(l10n.speechLanguageYue),
          ),
          findsWidgets,
        );
        expect(fixture.provider.calls, 0);

        await t.pumpWidget(const SizedBox());
        await t.pumpAndSettle();
        final restored = BailianSettings();
        await restored.initialize();
        await fixture.mount(
          t,
          w,
          speech: restored,
          locale: const Locale('en'),
          brightness: brightness,
        );
        await _tap(t, find.byType(NavigationDestination).last);
        expect(find.text('Live transcription language'), findsNothing);
        await _tap(t, live);
        await _reveal(t, cloud);
        expect(t.widget<ListTile>(cloud).selected, isTrue);
        expect(cloudText('Mixed languages'), findsOneWidget);
        expect(cloudText('Cantonese'), findsOneWidget);
        await _tap(t, cloud);
        await _reveal(t, cantonese);
        await t.pumpAndSettle();
        expect(t.widget<ListTile>(cantonese).selected, isTrue);
        await _snap(t, w, 'live-language-en');
        await _tap(t, _key('live-language-ru'));
        expect(restored.connection!.language, BailianLanguage.ru);
        expectLanguageInLiveSheet('Russian');
        await _snap(t, w, 'live-return-en');
        await _tap(t, cloud);
        await _reveal(t, _key('live-language-ru'));
        expect(t.widget<ListTile>(_key('live-language-ru')).selected, isTrue);
        await _tap(t, auto);
        expect(restored.connection!.language, BailianLanguage.auto);
        expectLanguageInLiveSheet(l10n.speechLanguageAuto);
        await _reveal(t, fallback);
        await t.pumpAndSettle();
        expect(t.widget<SwitchListTile>(fallback).value, isFalse);
        await _tap(t, fallback);
        expect(restored.autoFallback, isTrue);
        await _reveal(t, find.text(l10n.speechAutoFallbackHint));
        await t.pumpAndSettle();
        await _snap(t, w, 'cloud-fallback-en');
        await _tap(t, onDevice);
        expect(find.byType(BottomSheet), findsNothing);
        expect(restored.enabled, isFalse);
        expect(restored.connection?.endpoint, endpoint);
      },
    );

    testWidgets(
      '$w shows recording and import sources and separate audio/text gap rows',
      (t) async {
        final f = _Fixture();
        await f.mount(t, w);
        Finder inRow(String id, String label) => find.descendant(
          of: _key('product-session-$id'),
          matching: find.textContaining(label),
        );
        expect(inRow('r1', l10n.homeRealtimeTextGap), findsOneWidget);
        expect(inRow('r1', l10n.homeOriginalAudioGap), findsNothing);
        expect(inRow('r1', l10n.homeLocalRecording), findsOneWidget);
        expect(inRow('r2', l10n.homeImportedAudio), findsOneWidget);
        await _snap(t, w, 'home');
        await t.pumpWidget(const SizedBox());
        await t.pumpAndSettle();
        final second = _Fixture();
        second.repo.records
          ..clear()
          ..addAll([
            _record('audio', '原音缺口', 27, 136, audioGap: true),
            _record('both', '两种缺口', 26, 136, audioGap: true, textGap: true),
          ]);
        await second.mount(t, w);
        expect(inRow('audio', l10n.homeRealtimeTextGap), findsNothing);
        expect(inRow('audio', l10n.homeOriginalAudioGap), findsOneWidget);
        expect(inRow('both', l10n.homeRealtimeTextGap), findsOneWidget);
        expect(inRow('both', l10n.homeOriginalAudioGap), findsOneWidget);
        await _snap(t, w, 'gap-cases');
        expect(t.takeException(), isNull);
      },
    );
    testWidgets(
      '$w navigates from Settings through catalog, model changes and use defaults',
      (t) async {
        final f = _Fixture();
        await f.mount(t, w);
        Future<void> tap(String k) => _tap(t, _key(k));
        await _tap(t, find.byType(NavigationDestination).last);
        await _snap(t, w, 'settings');
        await tap('settings-default-chat');
        await _snap(t, w, 'default');
        await tap('default-choice-ollama-qwen');
        expect(f.creds.value.defaultChatModelId, 'qwen');
        expect(f.creds.value.defaultSummaryModelId, isNull);
        await tap('product-ai-settings');
        expect(_key('ai-vendor-deepseek'), findsOneWidget);
        expect(_key('ai-vendor-ollama'), findsOneWidget);
        expect(_key('ai-vendor-dashscope'), findsOneWidget);
        await _snap(t, w, 'services');
        await tap('ai-vendor-deepseek');
        await _snap(t, w, 'vendor');
        await tap('ai-model-deep');
        await _snap(t, w, 'edit');
        await _enter(t, _key('ai-model'), 'temporary-review');
        await t.pumpAndSettle();
        if (w == 320) {
          await t.showKeyboard(_key('ai-model'));
          t.view.viewInsets = const FakeViewPadding(bottom: 250);
          await t.pumpAndSettle();
          await t.ensureVisible(_key('ai-model'));
          await t.pumpAndSettle();
          expect(
            t.getBottomLeft(_key('ai-model')).dy,
            lessThanOrEqualTo(390.1),
          );
          expect(_key('ai-save-model').hitTestable(), findsOneWidget);
          await _snap(t, w, 'edit-ime');
          t.view.resetViewInsets();
          await t.pumpAndSettle();
        }
        await _pop(t);
        await _snap(t, w, 'cancel');
        await _tap(t, find.text(l10n.svcKeepEditing));
        expect(
          t.widget<TextField>(_key('ai-model')).controller!.text,
          'temporary-review',
        );
        await _pop(t);
        await tap('ai-discard-edits');
        expect(
          f.creds.value.services.first.service.models.single.modelId,
          'demo-text-model',
        );
        await tap('ai-add-model');
        await _enter(t, _key('ai-model'), 'checked-text');
        await _enter(t, _key('ai-model-name'), '访谈备用');
        await tap('ai-save-model');
        final added = f.creds.value.services.first.service.models.last;
        expect(added.modelId, 'checked-text');
        await tap('ai-model-${added.id}');
        await _enter(t, _key('ai-model-name'), '会议备用');
        await tap('ai-save-model');
        expect(f.creds.value.services.first.service.models.last.name, '会议备用');
        await _pop(t);
        await tap('ai-add-service');
        await _snap(t, w, 'catalog');
        expect(_key('ai-purpose-file'), findsNothing);
        expect(find.text(l10n.svcFileLocal), findsNothing);
        await tap('ai-purpose-realtime');
        expect(_key('ai-preset-deepseek'), findsNothing);
        expect(_key('ai-preset-dashscope'), findsOneWidget);
        expect(find.text(l10n.svcFileLocal), findsOneWidget);
        expect(f.provider.calls, 0);
        await tap('ai-purpose-all');
        await _enter(t, _key('ai-directory-search'), 'OpenAI');
        await t.pumpAndSettle();
        await tap('ai-preset-openai');
        expect(_key('ai-api-key'), findsOneWidget);
        await _snap(t, w, 'openai-connection');
        await _pop(t);
        await _enter(t, _key('ai-directory-search'), '');
        await t.pumpAndSettle();
        await tap('ai-preset-deepseek');
        await tap('ai-add-connection');
        await _snap(t, w, 'add');
        await tap('ai-connection-options');
        await _enter(t, _key('ai-service-name'), '备用连接');
        await _enter(t, _key('ai-api-key'), 'fixture-only');
        await _enter(t, _key('ai-model'), 'new-connection-model');
        await tap('ai-save-settings');
        expect(
          f.creds.value.services
              .where((e) => e.service.presetId == 'deepseek')
              .length,
          2,
        );
        for (
          var i = 0;
          i < 5 && _key('product-ai-settings').evaluate().isEmpty;
          i++
        ) {
          await _pop(t);
        }

        expect(f.provider.calls, 0);
        expect(t.takeException(), isNull);
      },
    );
    testWidgets('$w shows provider refusal and keeps an editable draft', (
      t,
    ) async {
      final fixture = _Fixture(savedOpenAi: true);
      await fixture.mount(t, w);
      fixture.provider.denial = AiFailure(
        l10n.serviceReportedRegionUnavailable,
      );
      await _tap(t, _key('tab-ai'));
      const draft = '请帮我整理访谈提纲。';
      await _enter(t, _key('ai-hub-input'), draft);
      await _tap(t, _key('ai-hub-send'));
      expect(_key('ai-hub-confirm'), findsNothing);
      expect(fixture.provider.calls, 1);
      expect(
        find.textContaining(l10n.serviceReportedRegionUnavailable),
        findsWidgets,
      );
      expect(t.widget<TextField>(_key('ai-hub-input')).controller!.text, draft);
      expect(fixture.doc.saved!.conversations.single.draft, draft);
      expect(fixture.doc.saved!.conversations.single.records, isEmpty);
      await _snap(t, w, 'provider-refusal');
      expect(find.text(l10n.sendAgain), findsNothing);
      await _tap(t, find.text(l10n.switchModel));
      expect(fixture.provider.calls, 1);
      expect(t.widget<TextField>(_key('ai-hub-input')).controller!.text, draft);
      expect(find.byType(PopupMenuItem<Object>), findsWidgets);
    });
    testWidgets(
      '$w explicitly disabled services preserve a draft without a provider call',
      (t) async {
        {
          final f = _Fixture(savedOpenAi: true, disabled: true);
          await f.mount(t, w);
          await _tap(t, _key('tab-ai'));
          await _enter(t, _key('ai-hub-input'), '请帮我整理访谈提纲。');
          await _tap(t, _key('ai-hub-send'));
          expect(f.provider.calls, 0);
          expect(
            t.widget<TextField>(_key('ai-hub-input')).controller!.text,
            '请帮我整理访谈提纲。',
          );
          expect(find.text(l10n.svcRestricted), findsOneWidget);
          expect(_key('ai-hub-confirm'), findsNothing);
          expect(find.text(l10n.svcOfficialDocs), findsOneWidget);
          await _snap(t, w, 'blocked');
          await _tap(t, find.text(l10n.switchModel));
          await _tap(
            t,
            find.ancestor(
              of: find.text('192.168.1.20:11434 · Ollama · qwen-demo'),
              matching: find.byWidgetPredicate(
                (w) => w is CheckedPopupMenuItem,
              ),
            ),
          );
          expect(
            find.descendant(
              of: _key('ai-hub-model'),
              matching: find.text('Ollama · qwen-demo'),
            ),
            findsOneWidget,
          );
          expect(
            t.widget<TextField>(_key('ai-hub-input')).controller!.text,
            '请帮我整理访谈提纲。',
          );
          expect(f.provider.calls, 0);
          expect(f.creds.value.defaultChatModelId, 'old');
          await t.pumpWidget(const SizedBox());
          await t.pumpAndSettle();
        }
      },
    );
  }
}
