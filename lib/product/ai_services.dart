import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/ai/ai_model_discovery.dart';
import '../core/ai/ai_models.dart';
import '../core/ai/ai_ports.dart';
import '../core/ai/ai_presets.dart';
import '../core/ai/ai_provider.dart';
import '../core/ai/ai_session_engine.dart';
import '../core/ai/ai_storage.dart';
import '../core/asr/bailian_settings.dart';
import '../core/asr/speech_usage.dart';
import '../core/models/local_model_manager.dart'
    show PlatformLocalModelStorageProbe;
import '../l10n/app_localization.dart';

class _DetailWorkspace {
  _DetailWorkspace(this.engine);

  final AiSessionEngine engine;
  int viewers = 0;
  bool running = false;
}

class AiServices {
  AiServices({
    required this.credentials,
    required AiProvider provider,
    required this.documentStore,
    this.chatDocumentStore,
    this.speechSettings,
    this.readSpeechUsage = SpeechUsageStore.read,
    this.regionPolicy = const AiRegionPolicy(),
    AiModelDiscovery? modelDiscovery,
  }) : provider = PolicyCheckedAiProvider(provider, regionPolicy),
       _discovery = modelDiscovery ?? AiModelDiscovery();
  factory AiServices.platform({BailianSettings? speechSettings}) => AiServices(
    credentials: SecureAiCredentialStore(),
    provider: RoutingAiProvider(),
    documentStore: FileAiDocumentStore.new,
    speechSettings: speechSettings,
  );
  final AiCredentialStore credentials;
  final AiProvider provider;
  final AiDocumentStore Function(String directory) documentStore;
  final AiDocumentStore? chatDocumentStore;
  final BailianSettings? speechSettings;
  final Stream<SpeechUsage> Function(String directory) readSpeechUsage;
  final AiRegionPolicy regionPolicy;
  final AiModelDiscovery _discovery;
  final _generation = ValueNotifier<int>(0);
  Listenable get changes => _generation;

  final _details = <String, _DetailWorkspace>{};

  /// A citation may open a second detail page while the first is still mounted.
  AiSessionEngine acquireDetailEngine(String sessionId, AiDocumentStore store) {
    final entry = _details.putIfAbsent(
      sessionId,
      () => _DetailWorkspace(
        AiSessionEngine(
          sessionId: sessionId,
          provider: provider,
          credentialStore: credentials,
          documentStore: store,
        ),
      ),
    );
    entry.viewers++;
    return entry.engine;
  }

  void retainDetailEngine(AiSessionEngine engine) {
    final task = _details[engine.sessionId];
    if (task == null || !identical(task.engine, engine)) {
      throw StateError('Recording workspace is no longer open.');
    }
    task.viewers++;
  }

  AiSessionEngine? attachPostRecordingTask(String sessionId) {
    final task = _details[sessionId];
    if (task == null || !task.running) return null;
    task.viewers++;
    return task.engine;
  }

  /// Keep an approved recording summary alive while its detail route is closed.
  Future<void> runPostRecordingTask(
    AiSessionEngine engine,
    Future<void> Function() generate,
  ) async {
    final task = _details[engine.sessionId];
    if (task == null || task.running || !identical(task.engine, engine)) return;
    task.running = true;
    try {
      await generate();
    } finally {
      task.running = false;
      _releaseIfIdle(task);
    }
  }

  void releaseDetailEngine(AiSessionEngine engine) {
    final task = _details[engine.sessionId];
    if (task == null || !identical(task.engine, engine)) {
      engine.dispose();
      return;
    }
    task.viewers--;
    _releaseIfIdle(task);
  }

  void _releaseIfIdle(_DetailWorkspace task) {
    if (task.running || task.viewers != 0) return;
    _details.remove(task.engine.sessionId);
    task.engine.dispose();
  }

  AiServiceAvailability availability(String presetId, {String? baseUrl}) =>
      regionPolicy.availability(presetId, baseUrl: baseUrl);

  Future<List<String>> discoverModels({
    required String presetId,
    required AiApiKind apiKind,
    required String baseUrl,
    required String apiKey,
    required AiCancellation cancellation,
    bool includeAll = false,
    void Function(String, AiModelCapabilities)? onCapability,
  }) => _discovery.fetch(
    includeAll: includeAll,
    onCapability: onCapability,
    policy: regionPolicy,
    presetId: presetId,
    apiKind: apiKind,
    baseUrl: baseUrl,
    apiKey: apiKey,
    cancellation: cancellation,
  );

  Future<AiModelCapabilities?> describeNativeModel({
    required String presetId,
    required AiApiKind apiKind,
    required String baseUrl,
    required String apiKey,
    required String model,
    required AiCancellation cancellation,
  }) => _discovery.describeNative(
    policy: regionPolicy,
    presetId: presetId,
    apiKind: apiKind,
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    cancellation: cancellation,
  );

  AiSessionEngine createChatEngine() => AiSessionEngine.chat(
    provider: provider,
    credentialStore: credentials,
    documentStore: openChatDocumentStore(),
  );

  AiDocumentStore openChatDocumentStore() =>
      chatDocumentStore ??
      AppChatDocumentStore(
        getApplicationSupportDirectory,
        prepareDirectory: Platform.isIOS
            ? const PlatformLocalModelStorageProbe().prepareStorage
            : null,
      );

  /// A blank secure field only means "keep" while all destination properties match.
  AiServiceCredentials connectionCredential(
    AiServiceProfile profile, {
    String enteredKey = '',
    AiServiceCredentials? previous,
  }) {
    final changed =
        previous != null &&
        (previous.service.baseUrl != profile.baseUrl ||
            previous.service.presetId != profile.presetId ||
            previous.service.apiKind != profile.apiKind);
    final input = enteredKey.trim();
    final key = input.isEmpty && !changed ? previous?.apiKey ?? '' : input;
    if (changed &&
        key.isEmpty &&
        !aiPreset(profile.presetId).local &&
        !(profile.presetId == 'custom' &&
            isAiPrivateHost(Uri.parse(profile.baseUrl).host))) {
      throw AiFailure(l10n.theServiceAddressOrProtocolChangedEnter);
    }
    if (changed && profile.revision <= previous.service.revision) {
      profile = AiServiceProfile(
        id: profile.id,
        name: profile.name,
        apiKind: profile.apiKind,
        baseUrl: profile.baseUrl,
        models: profile.models,
        presetId: profile.presetId,
        revision: previous.service.revision + 1,
      );
    }
    return AiServiceCredentials(profile, key);
  }

  Future<AiCredentialCatalog> _edit(
    AiCredentialCatalog Function(AiCredentialCatalog) apply, {
    String? removedId,
  }) {
    return updateAiCatalog(credentials, apply, removedId: removedId).then((
      catalog,
    ) {
      _generation.value++;
      return catalog;
    });
  }

  /// Preserve all independent settings unless the referenced model was removed.
  AiCredentialCatalog _replaceServices(
    AiCredentialCatalog catalog,
    List<AiServiceCredentials> services,
  ) {
    bool exists(String? serviceId, String? modelId) => services.any(
      (s) =>
          s.service.id == serviceId &&
          s.service.models.any((m) => m.id == modelId),
    );
    bool removed(String? serviceId, String? modelId) =>
        catalog.services.any(
          (s) =>
              s.service.id == serviceId &&
              s.service.models.any((m) => m.id == modelId),
        ) &&
        !exists(serviceId, modelId);
    final clearChat = removed(
      catalog.defaultChatServiceId,
      catalog.defaultChatModelId,
    );
    final clearSummary = removed(
      catalog.defaultSummaryServiceId,
      catalog.defaultSummaryModelId,
    );
    return AiCredentialCatalog(
      services: services,
      remoteProcessingConsentVersion: catalog.remoteProcessingConsentVersion,
      defaultSummaryServiceId: clearSummary
          ? null
          : catalog.defaultSummaryServiceId,
      defaultSummaryModelId: clearSummary
          ? null
          : catalog.defaultSummaryModelId,
      defaultChatServiceId: clearChat ? null : catalog.defaultChatServiceId,
      defaultChatModelId: clearChat ? null : catalog.defaultChatModelId,
    );
  }

  Future<AiCredentialCatalog> saveConnection(
    AiServiceCredentials entry, {
    AiServiceCredentials? previous,
  }) => _edit((catalog) {
    final list = catalog.services.toList();
    final index = list.indexWhere((s) => s.service.id == entry.service.id);
    if (index < 0 && previous != null ||
        index >= 0 &&
            (previous == null ||
                previous.apiKey != list[index].apiKey ||
                jsonEncode(previous.service.toMap()) !=
                    jsonEncode(list[index].service.toMap()))) {
      throw AiFailure(l10n.aiConnectionChanged);
    }
    if (index < 0) {
      list.add(entry);
    } else {
      list[index] = entry;
    }
    return _replaceServices(catalog, list);
  });

  Future<AiCredentialCatalog> removeConnection(
    String id, {
    AiServiceCredentials? previous,
  }) => _edit((catalog) {
    final saved = catalog.services.where((s) => s.service.id == id).firstOrNull;
    if (saved == null ||
        previous != null &&
            (previous.apiKey != saved.apiKey ||
                jsonEncode(previous.service.toMap()) !=
                    jsonEncode(saved.service.toMap()))) {
      throw AiFailure(l10n.aiConnectionChanged);
    }
    return _replaceServices(
      catalog,
      catalog.services.where((s) => s.service.id != id).toList(),
    );
  }, removedId: id);

  Future<AiCredentialCatalog> setDefault(
    AiRunKind kind, {
    String? serviceId,
    String? modelProfileId,
  }) => _edit((catalog) {
    if (serviceId != null || modelProfileId != null) {
      final config = catalog
          .resolve(kind, serviceId: serviceId, modelProfileId: modelProfileId)
          .configuration;
      if (serviceId == null || modelProfileId == null) {
        throw AiFailure(l10n.chatChooseAvailableModel);
      }
      regionPolicy.check(config.presetId, config.baseUrl);
    }
    final chat = kind == AiRunKind.chat;
    return AiCredentialCatalog(
      services: catalog.services,
      remoteProcessingConsentVersion: catalog.remoteProcessingConsentVersion,
      defaultSummaryServiceId: chat
          ? catalog.defaultSummaryServiceId
          : serviceId,
      defaultSummaryModelId: chat
          ? catalog.defaultSummaryModelId
          : modelProfileId,
      defaultChatServiceId: chat ? serviceId : catalog.defaultChatServiceId,
      defaultChatModelId: chat ? modelProfileId : catalog.defaultChatModelId,
    );
  });
}
