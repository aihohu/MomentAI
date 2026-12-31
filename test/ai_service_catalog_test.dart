import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_model_discovery.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_ports.dart';
import 'package:momentai/core/ai/ai_presets.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/ai/ai_session_engine.dart';
import 'package:momentai/core/ai/ai_storage.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/pages/session_ai_page.dart'
    show AiChatModelOption, aiChatModelOptions;

void main() {
  test(
    'pickers keep detached profiles and reject stale edits and removals',
    () async {
      final initial = AiServiceCredentials(_profile(), 'initial-fixture');
      final store = _Catalog(_defaults(initial));
      final services = AiServices(
        credentials: store,
        provider: _Provider(),
        documentStore: (_) => _Document(),
      );
      final models = await services.readModels();
      final revision = services.revision;
      final choice = aiChatModelOptions(models).single;
      expect(choice.service, same(initial.service));
      expect(() => models.services.clear(), throwsUnsupportedError);
      expect(models.resolve(AiRunKind.summary).modelProfileId, choice.model.id);
      expect(
        jsonEncode(choice.service.toMap()),
        isNot(contains(initial.apiKey)),
      );

      final updated = await services.saveConnection(
        AiServiceCredentials(initial.service, 'rotated-fixture'),
        previous: initial,
      );
      expect(updated.services.single, same(initial.service));
      expect(
        (await services.readForEditing(choice.service)).apiKey,
        'rotated-fixture',
      );
      await expectLater(
        services.removeConnection(
          choice.serviceId,
          expected: choice.service,
          expectedRevision: revision,
        ),
        throwsA(isA<AiFailure>()),
      );

      final replacement = AiServiceCredentials(
        _profile(id: 'other'),
        'other-fixture',
      );
      store.value = _defaults(replacement);
      final current = await services.readModels();
      expect(
        AiChatModelOption.selected(current, AiRunKind.chat)?.serviceId,
        'other',
      );
      expect(
        AiChatModelOption.selected(
          current,
          AiRunKind.chat,
          serviceId: choice.serviceId,
          modelProfileId: choice.model.id,
        ),
        isNull,
      );
      await expectLater(
        services.readForEditing(choice.service),
        throwsA(isA<AiFailure>()),
      );
      store.value = _defaults(
        AiServiceCredentials(
          _profile(base: 'https://moved.example.test'),
          'different-fixture',
        ),
      );
      await expectLater(
        services.readForEditing(choice.service),
        throwsA(isA<AiFailure>()),
      );
      await expectLater(
        services.removeConnection(choice.serviceId, expected: choice.service),
        throwsA(isA<AiFailure>()),
      );
      expect(store.value.services.single.apiKey, 'different-fixture');
    },
  );

  for (final change in [
    'rotate',
    'delete',
    'redirect',
    'clear default',
    'pinned',
  ]) {
    test(
      'revalidates credentials after saving the running request ($change)',
      () async {
        final profile = _profile();
        final store = _Catalog(
          _defaults(AiServiceCredentials(profile, 'initial-fixture')),
        );
        final documents = _Document();
        final provider = _Provider();
        final engine = AiServices(
          credentials: store,
          provider: provider,
          documentStore: (_) => documents,
          chatDocumentStore: documents,
        ).createChatEngine();
        addTearDown(engine.dispose);
        await engine.ensureLoaded();
        final pinned = change == 'pinned';
        final id = await engine.createConversation(
          serviceId: pinned ? profile.id : null,
          modelProfileId: pinned ? profile.models.single.id : null,
        );
        await engine.saveDraft(id, 'pending');
        final request = await engine.prepareChat(
          conversationId: id,
          question: 'pending',
        );
        expect(request.preview, isNot(contains('initial-fixture')));
        expect(request.configuration.serviceId, profile.id);
        expect(engine.catalog.services.single, same(profile));
        documents.onSave = (doc) {
          if (doc.runs.lastOrNull?.status != AiRunStatus.running) return;
          store.value = switch (change) {
            'rotate' => _defaults(
              AiServiceCredentials(profile, 'rotated-fixture'),
            ),
            'delete' => AiCredentialCatalog.empty(),
            'redirect' => _defaults(
              AiServiceCredentials(
                _profile(base: 'https://moved.example.test'),
                'other-fixture',
              ),
            ),
            _ => AiCredentialCatalog(services: store.value.services),
          };
        };
        if (change == 'rotate' || pinned) {
          await engine.run(request, consent: true);
          expect(provider.calls, 1);
          expect(
            provider.receivedKey,
            pinned ? 'initial-fixture' : 'rotated-fixture',
          );
        } else {
          await expectLater(
            engine.run(request, consent: true),
            throwsA(isA<AiFailure>()),
          );
          expect(provider.calls, 0);
          expect(documents.value!.runs, isEmpty);
          expect(documents.value!.conversations.single.draft, 'pending');
        }
        expect(
          jsonEncode(documents.value!.toMap()),
          isNot(contains('-fixture')),
        );
      },
    );
  }

  for (final editing in [false, true]) {
    test(
      'same connection can be retried after interrupted readback (edit: $editing)',
      () async {
        final before = AiServiceCredentials(_profile(), 'old-fixture');
        final next = AiServiceCredentials(
          _profile(name: 'New name'),
          'new-fixture',
        );
        final store = _Catalog(
          editing ? _defaults(before) : AiCredentialCatalog.empty(),
        );
        final services = AiServices(
          credentials: store,
          provider: _Provider(),
          documentStore: (_) => _Document(),
        );
        store.failAfterWrite = true;
        Future<AiModelCatalog> submit() =>
            services.saveConnection(next, previous: editing ? before : null);
        await expectLater(submit(), throwsA(isA<AiFailure>()));
        expect(store.value.services.single.apiKey, next.apiKey);
        final saved = await submit();
        expect(saved.services.single.name, next.service.name);
        expect(saved.defaultChatModelId, editing ? 's-model' : isNull);
        final different = AiServiceCredentials(next.service, 'other-fixture');
        await expectLater(
          services.saveConnection(different, previous: editing ? before : null),
          throwsA(isA<AiFailure>()),
        );
        expect(store.value.services.single.apiKey, next.apiKey);
      },
    );
  }

  group('deleting a migrated connection', () {
    const legacy = SecureAiCredentialStore.legacyStorageKey;
    const current = SecureAiCredentialStore.storageKey;
    String oldValue(String key) => jsonEncode({
      'configuration': AiConfiguration(
        baseUrl: 'https://example.test/v1',
        model: 'legacy',
      ).toMap(),
      'apiKey': key,
    });
    late _TestKeychain storage;
    late SecureAiCredentialStore store;
    late AiServices services;
    setUp(() {
      storage = _TestKeychain();
      FlutterSecureStorage.setMockInitialValues({legacy: oldValue('first')});
      store = SecureAiCredentialStore(storage: storage);
      services = AiServices(
        credentials: store,
        provider: _Provider(),
        documentStore: (_) => _Document(),
      );
    });
    for (final hasNewCatalog in [false, true]) {
      test(
        'only the verified v1 fallback is removed (v2 present: $hasNewCatalog)',
        () async {
          final owner = (await store.read()).services.single;
          if (hasNewCatalog) {
            await services.saveConnection(
              AiServiceCredentials(_profile(id: 'other'), 'second'),
            );
            expect(await storage.read(key: legacy), oldValue('first'));
          }
          await services.removeConnection(owner.service.id, previous: owner);
          expect(await storage.read(key: legacy), isNull);
          final reopened = await SecureAiCredentialStore(
            storage: storage,
          ).read();
          expect(
            reopened.services.map((s) => s.service.id),
            hasNewCatalog ? ['other'] : <String>[],
          );
          expect(reopened.defaultChatModelId, isNull);
          expect(reopened.defaultSummaryModelId, isNull);
          if (hasNewCatalog) expect(reopened.services.single.apiKey, 'second');
          await storage.delete(key: current);
          expect((await store.read()).services, isEmpty);
        },
      );
    }
    test('a mismatched legacy key remains untouched', () async {
      final owner = (await store.read()).services.single;
      await store.save(await store.read());
      await storage.write(key: legacy, value: oldValue('unrelated'));
      await services.removeConnection(owner.service.id, previous: owner);
      expect(await storage.read(key: legacy), oldValue('unrelated'));
      expect((await store.read()).services, isEmpty);
    });
    for (final failWrite in [true, false]) {
      test(
        'failed ${failWrite ? "catalog save" : "legacy delete"} keeps both credentials available to retry',
        () async {
          final owner = (await store.read()).services.single;
          await services.saveConnection(
            AiServiceCredentials(_profile(id: 'other'), 'second'),
          );
          storage.failNextWrite = failWrite;
          storage.failNextDelete = !failWrite;
          await expectLater(
            services.removeConnection(owner.service.id, previous: owner),
            throwsA(isA<AiFailure>()),
          );
          expect(await storage.read(key: legacy), oldValue('first'));
          expect((await store.read()).services.map((s) => s.apiKey), [
            'first',
            'second',
          ]);
          await services.removeConnection(owner.service.id, previous: owner);
          expect(await storage.read(key: legacy), isNull);
          expect((await store.read()).services.single.apiKey, 'second');
        },
      );
    }
  });
  test(
    '25 templates have stable identities; the two self-hosted servers have no invented address',
    () {
      expect(aiProviderPresets.length, 25);
      expect(aiProviderPresets.map((p) => p.id).toSet().length, 25);
      final cloud = aiProviderPresets.where((p) => !p.local && !p.custom);
      expect(cloud.length, 22);
      for (final item in cloud) {
        expect(Uri.parse(item.baseUrl).scheme, 'https', reason: item.id);
        expect(Uri.parse(item.docsUrl).scheme, 'https', reason: item.id);
        expect(inferAiPreset(item.baseUrl), item.id);
      }
      expect(aiPreset('ollama').baseUrl, isEmpty);
      expect(aiPreset('lm-studio').baseUrl, isEmpty);
      expect(aiPreset('custom').custom, isTrue);
      expect(aiPreset('dashscope').supportsSpeech, isTrue);
      expect(aiPreset('anthropic').apiKind, AiApiKind.anthropic);
      expect(aiPreset('xai').modelIds, isEmpty);
      expect(aiPreset('deepseek').modelIds, [
        'deepseek-flash',
        'deepseek-v4-pro',
      ]);
    },
  );

  test(
    'legacy records classify by host, never by user alias; explicit IDs persist across editing',
    () {
      final legacy = _profile(
        id: 'personal',
        preset: 'custom',
        base: 'https://api.openai.com/v1',
      ).toMap()..remove('presetId');
      final old = AiServiceProfile.fromMap(Map<String, dynamic>.from(legacy));
      expect(old.presetId, 'openai');
      expect(old.id, 'personal');
      expect(old.models.single.id, 'personal-model');
      expect(
        AiServiceProfile.fromMap({
          ...legacy,
          'name': 'Claude',
          'baseUrl': 'https://mine.example/v1',
        }).presetId,
        'custom',
      );
      final saved = _profile(
        preset: 'dashscope',
        base: 'https://work.cn-beijing.maas.aliyuncs.com/compatible-mode/v1',
      );
      expect(
        AiServiceProfile.fromMap(
          Map<String, dynamic>.from(saved.toMap()),
        ).presetId,
        'dashscope',
      );
      expect(
        AiConfiguration.fromProfiles(saved, saved.models.first).presetId,
        'dashscope',
      );
    },
  );

  test('all official providers are available without region evidence', () {
    const policy = AiRegionPolicy();
    for (final id in ['openai', 'anthropic', 'gemini']) {
      expect(policy.availability(id), AiServiceAvailability.available);
      expect(
        policy.availability('custom', baseUrl: aiPreset(id).baseUrl),
        AiServiceAvailability.available,
      );
    }
    expect(
      const AiRegionPolicy(
        disabledPresetIds: {'deepseek'},
      ).availability('deepseek'),
      AiServiceAvailability.restricted,
    );
  });

  test(
    'an existing restricted default cannot test, discover, summarize or send linked or ordinary chats',
    () async {
      final disabled = <String>{};
      final policy = AiRegionPolicy(disabledPresetIds: disabled);
      final provider = _Provider();
      final previous = AiServiceCredentials(
        _profile(preset: 'custom', base: 'https://api.openai.com/v1'),
        'test-only',
      );
      final store = _Catalog(_defaults(previous));
      var networkCreations = 0;
      final services = AiServices(
        credentials: store,
        provider: provider,
        regionPolicy: policy,
        modelDiscovery: AiModelDiscovery(
          clientFactory: () {
            networkCreations++;
            throw StateError('unexpected transport');
          },
        ),
        documentStore: (_) => _Document(),
        chatDocumentStore: _Document(),
      );
      final engine = services.createChatEngine();
      final legacy = AiSessionEngine(
        sessionId: 'r',
        provider: services.provider,
        credentialStore: store,
        documentStore: _Document(),
      );
      addTearDown(engine.dispose);
      addTearDown(legacy.dispose);
      await Future.wait([engine.ensureLoaded(), legacy.ensureLoaded()]);
      final id = await engine.createConversation();
      await engine.saveDraft(id, 'kept draft');
      final request = await engine.prepareChat(
        conversationId: id,
        question: 'kept draft',
      );
      final source = AiSourceSnapshot(
        sessionId: 'r',
        title: 'Scope',
        text: 'selected text',
        textLayer: 'plain',
        hasGaps: false,
      );
      final summary = await legacy.prepare(source, AiRunKind.summary);
      disabled.add('openai');
      await expectLater(
        legacy.run(summary, consent: true),
        throwsA(isA<AiFailure>()),
      );
      await expectLater(
        engine.run(request, consent: true),
        throwsA(isA<AiFailure>()),
      );
      await expectLater(
        engine.prepareChat(conversationId: id, question: 'retry'),
        throwsA(isA<AiFailure>()),
      );
      final linked = await engine.createConversation(records: {'r': 'Scope'});
      await expectLater(
        engine.prepareChat(
          conversationId: linked,
          question: 'ask',
          source: source,
        ),
        throwsA(isA<AiFailure>()),
      );
      await expectLater(
        legacy.prepare(source, AiRunKind.summary),
        throwsA(isA<AiFailure>()),
      );
      final selected = AiCredentials(
        AiConfiguration.fromProfiles(
          previous.service,
          previous.service.models.single,
        ),
        previous.apiKey,
      );
      await expectLater(
        services.provider.generate(selected, [
          const AiMessage('user', 'OK'),
        ], AiCancellation()).drain<void>(),
        throwsA(isA<AiFailure>()),
      );

      await expectLater(
        services.discoverModels(
          presetId: 'custom',
          apiKind: AiApiKind.openAiCompatible,
          baseUrl: previous.service.baseUrl,
          apiKey: previous.apiKey,
          cancellation: AiCancellation(),
        ),
        throwsA(isA<AiFailure>()),
      );
      expect(networkCreations, 0);
      expect(provider.calls, 0);
      expect(store.value.defaultChatServiceId, previous.service.id);
      expect(store.value.services.single.apiKey, 'test-only');
      expect(store.value.hasRemoteProcessingConsent, isFalse);
      expect(engine.document.runs, isEmpty);
      expect(engine.document.conversations.first.draft, 'kept draft');
      disabled.clear();
      await engine.run(
        await engine.prepareChat(conversationId: id, question: 'kept draft'),
        consent: true,
      );
      expect(provider.calls, 1);
    },
  );

  test(
    'concurrent edits preserve defaults, allow clearing and reject stale sibling changes',
    () async {
      final store = _Catalog(AiCredentialCatalog.empty());
      final service = AiServices(
        credentials: store,
        provider: _Provider(),
        documentStore: (_) => _Document(),
      );
      var notifications = 0;
      service.changes.addListener(() => notifications++);
      expect(store.reads, 0);
      final a = AiServiceCredentials(_profile(id: 'a'), 'key-a');
      final b = AiServiceCredentials(_profile(id: 'b'), 'key-b');
      await Future.wait([service.saveConnection(a), service.saveConnection(b)]);
      expect(store.value.services.length, 2);
      expect(store.value.defaultChatModelId, null);
      await Future.wait([
        service.setDefault(
          AiRunKind.chat,
          serviceId: 'a',
          modelProfileId: 'a-model',
        ),
        service.setDefault(
          AiRunKind.summary,
          serviceId: 'b',
          modelProfileId: 'b-model',
        ),
      ]);
      final replacement = service.connectionCredential(
        _profile(id: 'b', name: 'Changed'),
        previous: b,
      );
      await service.saveConnection(replacement, previous: b);
      await expectLater(
        service.saveConnection(b, previous: b),
        throwsA(isA<AiFailure>()),
      );
      expect(store.value.defaultChatModelId, 'a-model');
      expect(store.value.defaultSummaryModelId, 'b-model');
      await service.setDefault(AiRunKind.summary);
      await service.removeConnection('b');
      expect(store.value.defaultChatModelId, 'a-model');
      await service.removeConnection('a');
      expect(store.value.defaultChatModelId, isNull);
      expect(notifications, 8);
    },
  );

  test(
    'changing target can never reuse the prior secret; private HTTP never sends any secret',
    () {
      final service = AiServices(
        credentials: _Catalog(AiCredentialCatalog.empty()),
        provider: _Provider(),
        documentStore: (_) => _Document(),
      );
      final previous = AiServiceCredentials(
        _profile(base: 'https://example.test/v1'),
        'old-fixture',
      );
      expect(
        service
            .connectionCredential(
              _profile(base: 'https://example.test/v1/'),
              previous: previous,
            )
            .apiKey,
        'old-fixture',
      );
      expect(
        () => service.connectionCredential(
          _profile(base: 'https://different.example.test/v1'),
          previous: previous,
        ),
        throwsA(isA<AiFailure>()),
      );
      expect(
        service
            .connectionCredential(
              _profile(base: 'https://different.example.test/v1'),
              previous: previous,
              enteredKey: 'bound-fixture',
            )
            .apiKey,
        'bound-fixture',
      );
      final lan = _profile(
        preset: 'ollama',
        base: 'http://192.168.1.2:11434/v1',
      );
      expect(
        service.connectionCredential(lan, previous: previous).apiKey,
        isEmpty,
      );
      expect(
        () => service.connectionCredential(lan, enteredKey: 'explicit-fixture'),
        throwsA(isA<AiFailure>()),
      );
      for (final url in [
        'http://example.org',
        'http://public.local',
        'http://8.8.8.8',
        'http://169.254.169.254',
        'http://name@127.0.0.1/v1',
        'http://127.0.0.1/v1?k=v',
      ]) {
        expect(
          () => _profile(preset: 'ollama', base: url),
          throwsA(isA<AiFailure>()),
          reason: url,
        );
      }
      expect(
        () => _profile(preset: 'deepseek', base: 'http://192.168.1.1'),
        throwsA(isA<AiFailure>()),
      );
      expect(aiAuthHeaders('mimo', AiApiKind.openAiCompatible, 'fixture'), {
        'api-key': 'fixture',
      });
      expect(
        aiAuthHeaders('anthropic', AiApiKind.anthropic, 'fixture')['x-api-key'],
        'fixture',
      );
    },
  );

  test(
    'deleting one model invalidates just its default and leaves its sibling selected',
    () async {
      final main = _profile(id: 'research');
      final added = AiModelProfile(
        id: 'second',
        name: 'Second',
        modelId: 'model-two',
      );
      final profile = AiServiceProfile(
        id: main.id,
        name: main.name,
        apiKind: main.apiKind,
        baseUrl: main.baseUrl,
        presetId: main.presetId,
        models: [...main.models, added],
      );
      final stored = AiServiceCredentials(profile, 'fixture');
      final catalog = _Catalog(_defaults(stored));
      final services = AiServices(
        credentials: catalog,
        provider: _Provider(),
        documentStore: (_) => _Document(),
      );
      await services.setDefault(
        AiRunKind.chat,
        serviceId: main.id,
        modelProfileId: added.id,
      );
      await services.saveConnection(
        services.connectionCredential(main, previous: stored),
        previous: stored,
      );
      expect(catalog.value.defaultSummaryModelId, main.models.first.id);
      expect(catalog.value.defaultChatModelId, isNull);
      expect(
        () => catalog.value.resolve(AiRunKind.chat),
        throwsA(isA<AiFailure>()),
      );
    },
  );

  test(
    'a restriction arriving during local intent persistence rolls back the unsent draft',
    () async {
      final disabled = <String>{};
      final policy = AiRegionPolicy(disabledPresetIds: disabled);
      final fixture = AiServiceCredentials(
        _profile(preset: 'openai', base: 'https://api.openai.com/v1'),
        'fixture',
      );
      final documents = _Document();
      final generator = _Provider();
      final services = AiServices(
        credentials: _Catalog(_defaults(fixture)),
        provider: generator,
        documentStore: (_) => documents,
        chatDocumentStore: documents,
        regionPolicy: policy,
      );
      final engine = services.createChatEngine();
      addTearDown(engine.dispose);
      await engine.ensureLoaded();
      final id = await engine.createConversation();
      await engine.saveDraft(id, 'pending');
      final request = await engine.prepareChat(
        conversationId: id,
        question: 'pending',
      );
      documents.onSave = (doc) {
        if (doc.runs.isNotEmpty) disabled.add('openai');
      };
      await expectLater(
        engine.run(request, consent: true),
        throwsA(isA<AiFailure>()),
      );
      expect(generator.calls, 0);
      expect(documents.value!.runs, isEmpty);
      expect(documents.value!.conversations.single.draft, 'pending');
      expect(engine.busy, isFalse);
    },
  );

  test(
    'real HTTP loopback transport lists models and streams without auth, never follows redirects',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var redirect = false;
      final paths = <String>[], headers = <String?>[];
      final bodies = <String>[];
      server.listen((request) async {
        paths.add(request.uri.path);
        headers.add(request.headers.value('authorization'));
        if (redirect) {
          request.response.statusCode = 302;
          request.response.headers.set('location', '/another-machine');
        } else if (request.method == 'GET') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'data': [
                {'id': 'local:small'},
                {'id': 'local:small'},
                {'id': 'text-embedding-large'},
              ],
            }),
          );
        } else {
          bodies.add(await utf8.decoder.bind(request).join());
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.write(
            'data: {"choices":[{"index":0,"delta":{"content":"OK"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
          );
        }
        await request.response.close();
      });
      final service = AiServices(
        credentials: _Catalog(AiCredentialCatalog.empty()),
        provider: RoutingAiProvider(),
        documentStore: (_) => _Document(),
      );
      final base = 'http://127.0.0.1:${server.port}/v1';
      Future<List<String>> discover() => service.discoverModels(
        presetId: 'ollama',
        apiKind: AiApiKind.openAiCompatible,
        baseUrl: base,
        apiKey: '',
        cancellation: AiCancellation(),
      );
      expect(await discover(), ['local:small']);
      final profile = _profile(base: base, preset: 'lm-studio');
      final selected = AiCredentials(
        AiConfiguration.fromProfiles(profile, profile.models.first),
        '',
      );
      final output = await service.provider.generate(selected, [
        const AiMessage('user', 'Only this question'),
      ], AiCancellation()).toList();
      expect(output.any((e) => e.finished), isTrue);
      expect(bodies.single, contains('Only this question'));
      redirect = true;
      await expectLater(discover(), throwsA(isA<AiFailure>()));
      expect(paths, ['/v1/models', '/v1/chat/completions', '/v1/models']);
      expect(headers, everyElement(isNull));
    },
  );
}

AiServiceProfile _profile({
  String id = 's',
  String preset = 'custom',
  String base = 'https://example.test/v1',
  String name = 'Personal',
}) => AiServiceProfile(
  id: id,
  name: name,
  presetId: preset,
  apiKind: AiApiKind.openAiCompatible,
  baseUrl: base,
  models: [AiModelProfile(id: '$id-model', name: 'Text', modelId: 'model')],
);

AiCredentialCatalog _defaults(AiServiceCredentials s) => AiCredentialCatalog(
  services: [s],
  defaultChatServiceId: s.service.id,
  defaultChatModelId: s.service.models.first.id,
  defaultSummaryServiceId: s.service.id,
  defaultSummaryModelId: s.service.models.first.id,
);

class _TestKeychain extends FlutterSecureStorage {
  bool failNextWrite = false, failNextDelete = false;
  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('simulated write failure');
    }
    await super.write(key: key, value: value);
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (failNextDelete) {
      failNextDelete = false;
      throw StateError('simulated delete failure');
    }
    await super.delete(key: key);
  }
}

class _Catalog implements AiCredentialStore {
  _Catalog(this.value);
  AiCredentialCatalog value;
  int reads = 0;
  bool failAfterWrite = false;
  @override
  Future<AiCredentialCatalog> read() async {
    reads++;
    return value;
  }

  @override
  Future<void> save(AiCredentialCatalog v) async {
    value = v;
    if (failAfterWrite) {
      failAfterWrite = false;
      throw AiFailure('readback');
    }
  }

  @override
  Future<void> delete() async {
    value = AiCredentialCatalog.empty();
  }
}

class _Document implements AiDocumentStore {
  AiDocument? value;
  void Function(AiDocument)? onSave;
  @override
  Future<AiDocument> read(String id) async => value ?? AiDocument(id, []);
  @override
  Future<void> save(AiDocument doc) async {
    value = doc;
    onSave?.call(doc);
  }
}

class _Provider implements AiProvider {
  int calls = 0;
  String? receivedKey;
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) async* {
    calls++;
    receivedKey = credentials.apiKey;
    yield const AiStreamEvent(text: 'OK', finished: true);
  }
}
