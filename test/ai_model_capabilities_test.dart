import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_model_discovery.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_presets.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/product/pages/session_ai_page.dart';

const _kind = AiApiKind.openAiCompatible;
void main() {
  test('task eligibility uses exact connection, model and API protocol', () {
    final url = aiPreset('openai').baseUrl;
    AiServiceProfile service(
      String base, {
      String preset = 'openai',
      AiApiKind kind = _kind,
    }) => AiServiceProfile(
      id: 's',
      name: 'service',
      presetId: preset,
      baseUrl: base,
      apiKind: kind,
      models: [
        for (final id in [
          'gpt-4.1',
          'gpt-image-2.5-sunburst',
          'text-embedding-3-small',
          'whisper-1',
          'legacy-custom',
        ])
          AiModelProfile(id: id, name: id, modelId: id),
      ],
    );
    final official = service(url);
    final catalog = AiCredentialCatalog(
      services: [AiServiceCredentials(official, 'test')],
    );
    expect(aiChatModelOptions(catalog.models).map((o) => o.model.id), [
      'gpt-4.1',
      'legacy-custom',
    ]);
    for (final kind in AiRunKind.values) {
      expect(
        () =>
            catalog.resolve(kind, serviceId: 's', modelProfileId: 'whisper-1'),
        throwsA(isA<AiFailure>()),
      );
      expect(
        catalog
            .resolve(kind, serviceId: 's', modelProfileId: 'legacy-custom')
            .configuration
            .model,
        'legacy-custom',
      );
    }
    expect(official.capabilitiesFor(official.models.first)!.outputs, {
      AiModality.text,
    });
    for (final other in [
      service('$url/proxy'),
      service(url, preset: 'custom'),
      service(url, kind: AiApiKind.anthropic),
    ]) {
      expect(other.capabilitiesFor(other.models.first), isNull);
    }
  });
  test(
    'stored metadata survives reopening but cannot follow an edited destination',
    () {
      const base = 'http://127.0.0.1:11434/v1';
      final model = AiModelProfile(
        id: 'm',
        name: '图文助手',
        modelId: 'demo-vision-chat',
        evidence: const AiCapabilityEvidence(
          'ollama',
          _kind,
          base,
          'demo-vision-chat',
          AiModelCapabilities.vision,
        ),
      );
      AiServiceProfile owner(String url, AiModelProfile m) => AiServiceProfile(
        id: 'local',
        name: 'Local',
        presetId: 'ollama',
        apiKind: _kind,
        baseUrl: url,
        models: [m],
      );
      final saved = AiServiceProfile.fromMap(owner(base, model).toMap());
      expect(
        saved.capabilitiesFor(saved.models.single)!.inputs,
        contains(AiModality.image),
      );
      final moved = owner('$base/other', saved.models.single);
      expect(moved.models.single.evidence, isNull);
      expect(
        owner(base, moved.models.single).capabilitiesFor(moved.models.single),
        isNull,
      );
      expect(
        AiModelProfile.fromMap({
          ...model.toMap(),
          'capabilities': {'in': 123},
        }).evidence,
        isNull,
      );
    },
  );
  test(
    'native capability reads use scoped metadata endpoints without prompts or media',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final paths = <String>[], bodies = <String>[], auth = <String?>[];
      var redirect = false;
      server.listen((r) async {
        paths.add(r.uri.path);
        bodies.add(await utf8.decoder.bind(r).join());
        auth.add(r.headers.value('authorization'));
        if (redirect) {
          r.response.statusCode = 302;
          r.response.headers.set('Location', '/outside');
        } else {
          r.response.headers.contentType = ContentType.json;
          r.response.write(
            jsonEncode(switch (r.uri.path) {
              '/office/api/show' => {
                'capabilities': ['completion', 'vision'],
              },
              '/office/api/v1/models' => {
                'models': [
                  {
                    'key': 'vision',
                    'type': 'llm',
                    'capabilities': {'vision': true},
                  },
                  {
                    'key': 'embed',
                    'type': 'embedding',
                    'loaded_instances': [
                      {'id': 'alias'},
                    ],
                  },
                ],
              },
              _ => {
                'data': [
                  {'id': 'name-only-vision'},
                  {'id': 'dense', 'type': 'embedding'},
                  {
                    'id': 'media',
                    'architecture': {
                      'input_modalities': ['text', 'video'],
                      'output_modalities': ['text'],
                    },
                  },
                ],
              },
            }),
          );
        }
        await r.response.close();
      });
      final discovery = AiModelDiscovery(),
          url = 'http://127.0.0.1:${server.port}/office/v1';
      Future<AiModelCapabilities?> read(String preset, String model) =>
          discovery.describeNative(
            policy: const AiRegionPolicy(),
            presetId: preset,
            apiKind: _kind,
            baseUrl: url,
            apiKey: '',
            model: model,
            cancellation: AiCancellation(),
          );
      expect((await read('ollama', 'demo-vision-chat'))!.inputs, {
        AiModality.text,
        AiModality.image,
      });
      expect((await read('lm-studio', 'alias'))!.task, AiModelTask.embedding);
      expect(await read('lm-studio', 'unlisted'), isNull);
      final reports = <String, AiModelCapabilities>{};
      expect(
        await discovery.fetch(
          policy: const AiRegionPolicy(),
          presetId: 'custom',
          apiKind: _kind,
          baseUrl: url,
          apiKey: '',
          cancellation: AiCancellation(),
          includeAll: true,
          onCapability: (id, c) => reports[id] = c,
        ),
        ['name-only-vision', 'dense', 'media'],
      );
      expect(reports.keys, ['dense', 'media']);
      expect(reports['media']!.inputs, contains(AiModality.video));
      redirect = true;
      await expectLater(
        read('ollama', 'demo-vision-chat'),
        throwsA(isA<AiFailure>()),
      );
      expect(paths, [
        '/office/api/show',
        '/office/api/v1/models',
        '/office/api/v1/models',
        '/office/v1/models',
        '/office/api/show',
      ]);
      expect(jsonDecode(bodies.first), {'model': 'demo-vision-chat'});
      expect(bodies.sublist(1, 4), everyElement(isEmpty));
      expect(auth, everyElement(isNull));
    },
  );
}
