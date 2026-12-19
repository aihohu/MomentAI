import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:momentai/l10n/app_localization.dart';

import 'ai_models.dart';
import 'ai_presets.dart';
import 'ai_provider.dart';

/// Lists only when the user requests it. A listed model ID is not proof of chat
/// capability or generation entitlement. May run before any model is configured.
class AiModelDiscovery {
  AiModelDiscovery({HttpClient Function()? clientFactory})
    : _clientFactory = clientFactory ?? HttpClient.new;
  final HttpClient Function() _clientFactory;

  Future<List<String>> fetch({
    required AiRegionPolicy policy,
    required String presetId,
    required AiApiKind apiKind,
    required String baseUrl,
    required String apiKey,
    required AiCancellation cancellation,
    void Function(String, AiModelCapabilities)? onCapability,
    bool includeAll = false,
  }) async {
    cancellation.check();
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final invalid = aiAddressError(base, presetId);
    if (invalid != null) throw AiFailure(invalid);
    policy.check(presetId, base);
    final preset = aiPreset(presetId);
    if (!preset.supportsDiscovery) throw AiFailure(l10n.aiDiscoveryUnavailable);
    final key = apiKey.trim();
    validateAiKey(key, presetId, base);
    final modelList = _modelsUri(base, apiKind);
    final client = _clientFactory();
    client.connectionTimeout = const Duration(seconds: 10);
    if (modelList.scheme == 'http') client.findProxy = (_) => 'DIRECT';
    final timeout = Timer(const Duration(seconds: 20), () {
      client.close(force: true);
    });
    cancellation.onCancel(() => client.close(force: true));
    final models = <String>{};
    var byteCount = 0;
    String? cursor;
    final cursors = <String>{};
    try {
      do {
        cancellation.check();
        policy.check(presetId, base);
        final uri = apiKind == AiApiKind.anthropic
            ? modelList.replace(
                queryParameters: {'limit': '100', 'after_id': ?cursor},
              )
            : modelList;
        final request = await client.getUrl(uri);
        final json = await _read(
          request,
          aiAuthHeaders(presetId, apiKind, key),
          cancellation,
          (count) {
            byteCount += count;
            return byteCount;
          },
        );
        if (json is! Map || json['data'] is! List) {
          throw AiFailure(l10n.aiDiscoveryUnavailable);
        }
        for (final row in json['data'] as List) {
          if (row is! Map || row['id'] is! String) continue;
          final id = (row['id'] as String).trim();
          if (id.isEmpty ||
              id.length > 200 ||
              id.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
            continue;
          }
          final modality = row['type'];
          if (!includeAll &&
              modality is String &&
              const {
                'audio',
                'image',
                'video',
                'embedding',
                'rerank',
              }.contains(modality)) {
            continue;
          }
          if (!includeAll && _nonChatModel.hasMatch(id.toLowerCase())) continue;
          final details = _listedCapabilities(row);
          if (details != null) onCapability?.call(id, details);
          models.add(id);
          if (models.length > 5000) throw AiFailure(l10n.aiModelListLarge);
        }
        cursor = null;
        if (apiKind == AiApiKind.anthropic && json['has_more'] == true) {
          final next = json['last_id'];
          if (next is! String ||
              next.isEmpty ||
              next.length > 200 ||
              !cursors.add(next) ||
              cursors.length > 50) {
            throw AiFailure(l10n.aiDiscoveryUnavailable);
          }
          cursor = next;
        }
      } while (cursor != null);
      cancellation.check();
      return List.unmodifiable(models);
    } on AiFailure {
      rethrow;
    } catch (_) {
      cancellation.check();
      throw AiFailure(l10n.aiDiscoveryUnavailable);
    } finally {
      timeout.cancel();
      client.close(force: true);
    }
  }

  static AiModelCapabilities? _listedCapabilities(Map row) {
    final arch = row['architecture'];
    if (arch is! Map) {
      if (row['type'] == 'embedding' || row['type'] == 'embeddings') {
        return const AiModelCapabilities(AiModelTask.embedding, {}, {
          AiModality.vector,
        });
      }
      return null;
    }
    Set<AiModality>? modes(Object? raw) {
      if (raw is! List || raw.isEmpty) return null;
      final values = <AiModality>{};
      for (final item in raw) {
        final value = AiModality.values
            .where(
              (e) =>
                  e.name == item ||
                  (e == AiModality.vector && item == 'embeddings'),
            )
            .firstOrNull;
        if (value == null) return null;
        values.add(value);
      }
      return values;
    }

    final inputs = modes(arch['input_modalities']),
        outputs = modes(arch['output_modalities']);
    if (inputs == null || outputs == null || outputs.length != 1) return null;
    final task = switch (outputs.single) {
      AiModality.vector => AiModelTask.embedding,
      AiModality.image => AiModelTask.imageGeneration,
      AiModality.text when inputs.contains(AiModality.text) => AiModelTask.chat,
      _ => null,
    };
    return task == null ? null : AiModelCapabilities(task, inputs, outputs);
  }

  Future<AiModelCapabilities?> describeNative({
    required AiRegionPolicy policy,
    required String presetId,
    required AiApiKind apiKind,
    required String baseUrl,
    required String apiKey,
    required String model,
    required AiCancellation cancellation,
  }) async {
    cancellation.check();
    if (!{'ollama', 'lm-studio'}.contains(presetId) ||
        apiKind != AiApiKind.openAiCompatible ||
        model.trim().isEmpty) {
      throw AiFailure(l10n.aiDiscoveryUnavailable);
    }
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final invalid = aiAddressError(base, presetId);
    if (invalid != null) throw AiFailure(invalid);
    policy.check(presetId, base);
    final key = apiKey.trim();
    validateAiKey(key, presetId, base);
    final root = base
        .replaceFirst(RegExp(r'/chat/completions$'), '')
        .replaceFirst(RegExp(r'/v1$'), '');
    final ollama = presetId == 'ollama';
    final uri = Uri.parse(ollama ? '$root/api/show' : '$root/api/v1/models');
    final client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 10);
    if (uri.scheme == 'http') client.findProxy = (_) => 'DIRECT';
    final timer = Timer(
      const Duration(seconds: 20),
      () => client.close(force: true),
    );
    cancellation.onCancel(() => client.close(force: true));
    try {
      final request = await client.openUrl(ollama ? 'POST' : 'GET', uri);
      cancellation.check();
      if (ollama) request.headers.contentType = ContentType.json;
      var total = 0;
      final json = await _read(
        request,
        aiAuthHeaders(presetId, apiKind, key),
        cancellation,
        (n) => total += n,
        body: ollama ? {'model': model.trim()} : null,
      );
      if (json is! Map) throw AiFailure(l10n.aiDiscoveryUnavailable);
      return AiModelCapabilities.fromNative(presetId, json, model.trim());
    } on AiFailure {
      rethrow;
    } catch (_) {
      cancellation.check();
      throw AiFailure(l10n.aiDiscoveryUnavailable);
    } finally {
      timer.cancel();
      client.close(force: true);
    }
  }

  Future<Object?> _read(
    HttpClientRequest request,
    Map<String, String> headers,
    AiCancellation cancellation,
    int Function(int) total, {
    Map<String, String>? body,
  }) async {
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    headers.forEach(request.headers.set);
    if (body != null) request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close();
    cancellation.check();
    if (response.statusCode != 200) {
      throw await aiHttpFailure(
        response.statusCode,
        response,
        fallback: l10n.aiDiscoveryUnavailable,
      );
    }
    final bytes = <int>[];
    await for (final part in response) {
      cancellation.check();
      if (total(part.length) > 2 * 1024 * 1024) {
        throw AiFailure(l10n.aiModelListLarge);
      }
      bytes.addAll(part);
    }
    cancellation.check();
    return jsonDecode(utf8.decode(bytes));
  }

  static final _nonChatModel = RegExp(
    r'(^|[/.:_-])(embedding[s]?|whisper|tts|rerank|dall-e|sora|moderation|transcribe|realtime|imagegen)([/.:_-]|$)',
  );
  Uri _modelsUri(String base, AiApiKind kind) {
    if (kind == AiApiKind.anthropic) {
      final root = base.replaceFirst(RegExp(r'/messages$'), '');
      return Uri.parse(
        root.endsWith('/v1') ? '$root/models' : '$root/v1/models',
      );
    }
    return Uri.parse(
      "${base.replaceFirst(RegExp(r'/chat/completions$'), '')}/models",
    );
  }
}
