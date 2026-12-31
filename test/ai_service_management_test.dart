import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_model_discovery.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_ports.dart';
import 'package:momentai/core/ai/ai_presets.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/ai/ai_storage.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/pages/ai_settings_page.dart';

Finder _key(String id) => find.byKey(ValueKey(id));
Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, String id, String value) async {
  await tester.ensureVisible(_key(id));
  await tester.enterText(_key(id), value);
  await tester.pump();
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Future<void> _screen(
  WidgetTester tester,
  _Harness h, {
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: AiSettingsPage(services: h.services),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'deleting the last migrated model removes only its matching fallback after confirmation',
    (tester) async {
      final raw = jsonEncode({
        'configuration': AiConfiguration(
          baseUrl: aiPreset('deepseek').baseUrl,
          model: 'legacy',
        ).toMap(),
        'apiKey': 'migration-test',
      });
      FlutterSecureStorage.setMockInitialValues({
        SecureAiCredentialStore.legacyStorageKey: raw,
      });
      final store = SecureAiCredentialStore();
      final owner = (await store.read()).services.single;
      final services = AiServices(
        credentials: store,
        provider: _FakeProvider(),
        documentStore: (_) => throw StateError('No recording read'),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AiSettingsPage(services: services),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, _key('ai-vendor-${owner.service.presetId}'));
      await _tap(tester, _key('ai-model-${owner.service.models.single.id}'));
      Future<void> remove() async {
        await _tap(tester, _key('ai-model-actions'));
        await _tap(tester, find.text(l10n.deleteModel));
        expect(find.textContaining(l10n.svcRemoveLastModel), findsOneWidget);
      }

      await remove();
      await _tap(tester, find.text(l10n.cancel));
      expect((await store.read()).services.single.apiKey, 'migration-test');
      await remove();
      await _tap(tester, _key('ai-confirm-delete-service'));
      expect((await SecureAiCredentialStore().read()).services, isEmpty);
      expect(
        await const FlutterSecureStorage().read(
          key: SecureAiCredentialStore.legacyStorageKey,
        ),
        isNull,
      );
    },
  );
  testWidgets(
    'catalog creates a provider and additional models reuse the same credential',
    (tester) async {
      final h = _Harness();
      await _screen(tester, h);
      await _tap(tester, _key('ai-add-service'));
      await _type(tester, 'ai-directory-search', 'DeepSeek');
      await _tap(tester, _key('ai-preset-deepseek'));
      expect(_key('ai-base-url'), findsNothing);
      await _tap(tester, _key('ai-connection-options'));
      expect(
        tester.widget<TextField>(_key('ai-base-url')).controller!.text,
        aiPreset('deepseek').baseUrl,
      );
      await _tap(tester, _key('ai-connection-options'));
      await _type(tester, 'ai-api-key', 'first-test-key');
      await _type(tester, 'ai-model', 'test-first');
      await _tap(tester, _key('ai-save-settings'));
      final owner = h.store.value.services.single;
      expect(owner.service.models.single.name, 'test-first');
      expect(h.store.value.defaultChatModelId, isNull);
      expect(h.store.value.defaultSummaryModelId, isNull);
      expect(h.provider.requests, isEmpty);
      await _tap(tester, _key('ai-vendor-deepseek'));
      await _tap(tester, _key('ai-add-model'));
      expect(_key('ai-api-key'), findsNothing);
      expect(_key('ai-base-url'), findsNothing);
      await _type(tester, 'ai-model', 'test-second');
      await _type(tester, 'ai-model-name', '研究笔记');
      await _tap(tester, _key('ai-test-connection'));
      expect(find.textContaining(l10n.svcTestMessage), findsOneWidget);
      expect(h.provider.requests, isEmpty);
      await _tap(tester, _key('ai-confirm-test'));
      expect(h.provider.requests.single.single.content, l10n.replyOnlyWithOk);
      expect(h.provider.models.single, 'test-second');
      await _tap(tester, _key('ai-save-model'));
      final updated = h.store.value.services.single;
      expect(updated.service.models.map((m) => m.name), ['test-first', '研究笔记']);
      expect(updated.apiKey, owner.apiKey);
      expect(updated.service.id, owner.service.id);
      expect(h.store.value.defaultSummaryModelId, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('model removal failure stays visible and can be retried', (
    tester,
  ) async {
    final h = _Harness(seed: true);
    await _screen(tester, h);
    await _tap(tester, _key('ai-vendor-deepseek'));
    await _tap(tester, _key('ai-model-a'));
    h.store.failWrite = true;
    Future<void> removeModel() async {
      await _tap(tester, _key('ai-model-actions'));
      await _tap(tester, find.text(l10n.deleteModel));
      await _tap(tester, _key('ai-confirm-delete-service'));
    }

    await removeModel();
    expect(find.text(l10n.couldNotSaveTryAgain), findsOneWidget);
    expect(h.store.value.defaultChatModelId, 'a');
    expect(h.store.value.services.single.service.models, hasLength(2));
    h.store.failWrite = false;
    await removeModel();
    expect(_key('ai-model-actions'), findsNothing);
    expect(h.store.value.defaultChatModelId, isNull);
    expect(h.store.value.services.single.service.models.single.id, 'b');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'cancel retains credentials and siblings, deleting a default clears only that purpose',
    (tester) async {
      final h = _Harness(seed: true);
      await _screen(tester, h, size: const Size(320, 640), scale: 1.6);
      await _tap(tester, _key('ai-vendor-deepseek'));
      await _tap(tester, _key('ai-model-a'));
      await _type(tester, 'ai-model-name', '临时修改');
      await _back(tester);
      await _tap(tester, _key('ai-discard-edits'));
      expect(h.store.value.services.single.service.models.first.name, '已有模型');
      await _tap(tester, _key('ai-model-a'));
      await _tap(tester, _key('ai-model-actions'));
      await _tap(tester, find.text(l10n.deleteModel));
      expect(find.textContaining(l10n.svcRemoveImpact), findsOneWidget);
      expect(find.textContaining(l10n.aiChat), findsOneWidget);
      await _tap(tester, find.text(l10n.cancel));
      expect(h.store.value.defaultChatModelId, 'a');
      await _tap(tester, _key('ai-model-actions'));
      await _tap(tester, find.text(l10n.deleteModel));
      await _tap(tester, _key('ai-confirm-delete-service'));
      expect(h.store.value.defaultChatModelId, isNull);
      expect(h.store.value.defaultSummaryModelId, 'b');
      expect(h.store.value.services.single.service.models.single.id, 'b');
      expect(h.store.value.services.single.apiKey, 'saved-test-key');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'directory offers all official presets and matches brand names before any service call',
    (tester) async {
      final h = _Harness();
      await _screen(tester, h);
      await _tap(tester, _key('ai-add-service'));
      ListTile? option(String id) {
        final list = tester.widget<ListView>(_key('ai-directory-scroll'));
        final children =
            (list.childrenDelegate as SliverChildListDelegate).children;
        return children
            .whereType<ListTile>()
            .where((tile) => tile.key == Key('ai-preset-$id'))
            .firstOrNull;
      }

      expect(option('deepseek'), isNotNull);
      for (final id in ['openai', 'anthropic', 'gemini']) {
        expect(option(id), isNotNull);
      }
      for (final (query, id) in [
        ('谷歌', 'gemini'),
        ('clAuDe', 'anthropic'),
        ('ChatGPT', 'openai'),
      ]) {
        await _type(tester, 'ai-directory-search', query);
        final tile = option(id);
        expect(tile, isNotNull);
        expect(tile!.subtitle, isNull);
      }
      await _type(tester, 'ai-directory-search', ' ');
      expect(option('openai'), isNotNull);
      expect(h.provider.requests, isEmpty);
    },
  );
  testWidgets(
    'an explicitly disabled endpoint retains its documentation and never receives credentials',
    (tester) async {
      final h = _Harness(
        regionPolicy: const AiRegionPolicy(disabledPresetIds: {'openai'}),
      );
      await _screen(tester, h);
      await _tap(tester, _key('ai-add-service'));
      await _type(tester, 'ai-directory-search', 'OpenAI');
      List<MethodCall> docs = [];
      const channel = MethodChannel('org.hohu.momentai/provider_docs');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            docs.add(call);
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      await _tap(tester, _key('ai-preset-openai'));
      expect(find.text(l10n.svcRestrictedBody), findsOneWidget);
      await _tap(tester, find.text(l10n.svcOfficialDocs));
      expect(docs.single.arguments, {'url': aiPreset('openai').regionUrl});
      expect(_key('ai-api-key'), findsNothing);
      expect(h.provider.requests, isEmpty);
    },
  );

  testWidgets(
    'Ollama discovers only on request and custom addresses support manual model IDs',
    (tester) async {
      final discovery = _Discovery();
      final h = _Harness(discovery: discovery);
      await _screen(tester, h);
      await _tap(tester, _key('ai-add-service'));
      await _type(tester, 'ai-directory-search', 'ollama');
      await _tap(tester, _key('ai-preset-ollama'));
      await _type(tester, 'ai-base-url', 'http://192.168.1.30:11434/v1');
      expect(discovery.targets, isEmpty);
      await _tap(tester, _key('ai-discover-models'));
      await _tap(tester, find.text('office-local:8b'));
      expect(
        tester.widget<TextField>(_key('ai-model')).controller!.text,
        'office-local:8b',
      );
      await _tap(tester, _key('ai-save-settings'));
      expect(discovery.targets, ['http://192.168.1.30:11434/v1']);
      expect(h.store.value.services.single.apiKey, isEmpty);
      await _tap(tester, _key('ai-add-service'));
      await _type(tester, 'ai-directory-search', 'unlisted-company');
      await _tap(tester, find.text(l10n.svcAddCustom));
      await _type(tester, 'ai-base-url', 'https://inference.example.test/v1');
      await _type(tester, 'ai-model', 'work-text');
      await _tap(tester, _key('ai-save-settings'));
      expect(h.store.value.services.length, 1);
      await _type(tester, 'ai-api-key', 'custom-test-key');
      await _tap(tester, _key('ai-save-settings'));
      expect(h.store.value.services.last.service.presetId, 'custom');
      expect(
        h.store.value.services.last.service.models.single.modelId,
        'work-text',
      );
      expect(h.store.value.defaultChatModelId, isNull);
      expect(h.provider.requests, isEmpty);
    },
  );

  testWidgets(
    'Model Studio speech saves without changing the default and shares its provider with text',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final speech = BailianSettings();
      final h = _Harness(speech: speech);
      await _screen(tester, h);
      await _tap(tester, _key('ai-add-service'));
      await _tap(tester, _key('ai-purpose-realtime'));
      await _tap(tester, _key('ai-preset-dashscope'));
      await tester.enterText(
        find.byType(TextFormField).last,
        'speech-only-key',
      );
      await _tap(tester, find.text(l10n.save));
      expect(speech.enabled, isFalse);
      expect(speech.connection!.key, 'speech-only-key');
      await _tap(tester, _key('ai-vendor-dashscope'));
      expect(find.text(bailianModel), findsOneWidget);
      await _tap(tester, _key('ai-add-connection'));
      await _tap(tester, _key('ai-create-text'));
      await _type(tester, 'ai-api-key', 'separate-text-key');
      await _type(tester, 'ai-model', 'sample-text');
      await _tap(tester, _key('ai-save-settings'));
      expect(h.store.value.services.single.apiKey, 'separate-text-key');
      expect(speech.connection!.key, 'speech-only-key');
      expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
      await _back(tester);
      expect(find.textContaining('2 个模型'), findsOneWidget);
    },
  );
}

class _Harness {
  _Harness({
    bool seed = false,
    AiRegionPolicy? regionPolicy,
    BailianSettings? speech,
    AiModelDiscovery? discovery,
  }) {
    if (seed) {
      final entry = AiServiceCredentials(
        AiServiceProfile(
          id: 'ds',
          name: '工作',
          presetId: 'deepseek',
          apiKind: AiApiKind.openAiCompatible,
          baseUrl: aiPreset('deepseek').baseUrl,
          models: [
            AiModelProfile(id: 'a', name: '已有模型', modelId: 'model-a'),
            AiModelProfile(id: 'b', name: '已有总结', modelId: 'model-b'),
          ],
        ),
        'saved-test-key',
      );
      store.value = AiCredentialCatalog(
        services: [entry],
        defaultChatServiceId: 'ds',
        defaultChatModelId: 'a',
        defaultSummaryServiceId: 'ds',
        defaultSummaryModelId: 'b',
      );
    }
    services = AiServices(
      provider: provider,
      credentials: store,
      speechSettings: speech,
      modelDiscovery: discovery,
      documentStore: (_) => throw StateError('No recording read'),
      regionPolicy: regionPolicy ?? const AiRegionPolicy(),
    );
  }
  final provider = _FakeProvider();
  final store = _Store();
  late final AiServices services;
}

class _Store implements AiCredentialStore {
  bool failWrite = false;
  AiCredentialCatalog value = AiCredentialCatalog.empty();
  @override
  Future<AiCredentialCatalog> read() async => value;
  @override
  Future<void> save(AiCredentialCatalog catalog) async {
    if (failWrite) throw StateError('temporary write failure');
    value = catalog;
  }

  @override
  Future<void> delete() async {
    value = AiCredentialCatalog.empty();
  }
}

class _FakeProvider implements AiProvider {
  final requests = <List<AiMessage>>[];
  final models = <String>[];
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) async* {
    requests.add(messages);
    models.add(credentials.configuration.model);
    yield const AiStreamEvent(text: 'ok');
    yield const AiStreamEvent(finished: true);
  }
}

class _Discovery extends AiModelDiscovery {
  final targets = <String>[];
  @override
  Future<List<String>> fetch({
    required AiRegionPolicy policy,
    required String presetId,
    required AiApiKind apiKind,
    required String baseUrl,
    required String apiKey,
    required AiCancellation cancellation,
    bool includeAll = false,
    void Function(String, AiModelCapabilities)? onCapability,
  }) async {
    targets.add(baseUrl);
    return ['office-local:8b', 'office-local:14b'];
  }
}
