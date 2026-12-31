import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:momentai/l10n/app_localization.dart';

import 'ai_citation.dart';
import 'ai_failure.dart';
import 'ai_model_capabilities.dart';
import 'ai_presets.dart';
import 'ai_quote_index.dart';

export 'ai_citation.dart';
export 'ai_failure.dart';
export 'ai_model_capabilities.dart';
export 'ai_presets.dart' show AiApiKind, AiApiKindPresentation;

const aiCitationPromptVersion = 5;
const aiSummaryCitationVersion = 6;
const aiPromptVersion = 8;
const aiChatWorkspaceId = 'momentai-independent-chats-v1';
// Transport and persistence protection, not a model capability or product limit.
const aiMaximumOutputCharacters = 4 * 1024 * 1024;
const aiMaximumServices = 20;
const aiMaximumModelsPerService = 50;
const aiMaximumConversations = 30;
const aiRemoteProcessingConsentVersion = 1;

class AiCancelled extends AiFailure {
  const AiCancelled() : super('');
  @override
  String get message => l10n.generationStoppedTheProviderMayStillCharge;
}

void _validateIdentifier(String value, String message) {
  if (value.isEmpty ||
      value.length > 200 ||
      value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
    throw AiFailure(message);
  }
}

class AiModelProfile {
  AiModelProfile({
    required String id,
    required String name,
    required String modelId,
    this.evidence,
    this.outputTokenLimit,
    this.tokenLimitParameter = 'max_tokens',
    this.includeUsage = false,
  }) : id = id.trim(),
       name = name.trim(),
       modelId = modelId.trim() {
    _validateIdentifier(this.id, l10n.invalidModelConfigurationId);
    _validateIdentifier(this.name, l10n.enterAModelDisplayName);
    _validateIdentifier(this.modelId, l10n.enterAValidModelId);
    if ((outputTokenLimit != null && outputTokenLimit! <= 0) ||
        ![
          'max_tokens',
          'max_completion_tokens',
        ].contains(tokenLimitParameter)) {
      throw AiFailure(l10n.theOutputTokenBudgetMustBeA);
    }
  }

  factory AiModelProfile.fromMap(Map<String, dynamic> map) => AiModelProfile(
    id: map['id'] as String,
    name: map['name'] as String,
    modelId: map['modelId'] as String,
    outputTokenLimit: map['outputTokenLimit'] as int?,
    tokenLimitParameter: map['tokenLimitParameter'] as String? ?? 'max_tokens',
    includeUsage: map['includeUsage'] == true,
    evidence: AiCapabilityEvidence.read(map['capabilities']),
  );

  final AiCapabilityEvidence? evidence;
  final String id;
  final String name;
  final String modelId;
  final int? outputTokenLimit;
  final String tokenLimitParameter;
  final bool includeUsage;

  Map<String, Object> toMap() => {
    'id': id,
    'name': name,
    'modelId': modelId,
    'capabilities': ?evidence?.toMap(),
    'outputTokenLimit': ?outputTokenLimit,
    'tokenLimitParameter': tokenLimitParameter,
    'includeUsage': includeUsage,
  };
}

class AiServiceProfile {
  AiServiceProfile({
    required String id,
    required String name,
    required this.apiKind,
    required String baseUrl,
    required Iterable<AiModelProfile> models,
    this.revision = 1,
    String? presetId,
  }) : presetId = presetId ?? inferAiPreset(baseUrl.trim()),
       id = id.trim(),
       name = name.trim(),
       baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
       models = List.unmodifiable(
         models.map((model) {
           final evidence = model.evidence;
           if (evidence == null ||
               evidence.matches(
                 presetId ?? inferAiPreset(baseUrl.trim()),
                 apiKind,
                 baseUrl,
                 model.modelId,
               )) {
             return model;
           }
           return AiModelProfile.fromMap(model.toMap()..remove('capabilities'));
         }),
       ) {
    _validateIdentifier(this.id, l10n.invalidServiceConfigurationId);
    _validateIdentifier(this.name, l10n.enterAServiceName);
    final invalid = aiAddressError(this.baseUrl, this.presetId);
    if (invalid != null) throw AiFailure(invalid);
    if (this.models.isEmpty || this.models.length > aiMaximumModelsPerService) {
      throw AiFailure(l10n.eachServiceMustHaveModels);
    }
    if (this.models.map((model) => model.id).toSet().length !=
        this.models.length) {
      throw AiFailure(l10n.modelConfigurationIdsMustBeUniqueWithin);
    }
    if (revision < 1) throw AiFailure(l10n.invalidServiceConfigurationVersion);
  }

  factory AiServiceProfile.fromMap(Map<String, dynamic> map) =>
      AiServiceProfile(
        id: map['id'] as String,
        presetId: map['presetId'] as String?,
        name: map['name'] as String,
        apiKind: AiApiKind.values.byName(map['apiKind'] as String),
        baseUrl: map['baseUrl'] as String,
        models: (map['models'] as List).map(
          (value) =>
              AiModelProfile.fromMap(Map<String, dynamic>.from(value as Map)),
        ),
        revision: map['revision'] as int? ?? 1,
      );

  final String id;
  final String name;
  final String presetId;
  final AiApiKind apiKind;
  final String baseUrl;
  final List<AiModelProfile> models;
  final int revision;

  AiModelCapabilities? capabilitiesFor(AiModelProfile model) {
    final report = model.evidence;
    if (report != null &&
        report.matches(presetId, apiKind, baseUrl, model.modelId)) {
      return report.value;
    }
    return AiModelCapabilities.official(
      presetId,
      apiKind,
      baseUrl,
      model.modelId,
    );
  }

  // Existing manually configured chat models remain usable without metadata.
  bool allowsText(AiModelProfile model) =>
      (capabilitiesFor(model)?.task ?? AiModelTask.chat) == AiModelTask.chat;
  Iterable<AiModelProfile> get textModels => models.where(allowsText);

  Uri get endpoint {
    if (apiKind == AiApiKind.openAiCompatible) {
      return Uri.parse(
        baseUrl.endsWith('/chat/completions')
            ? baseUrl
            : '$baseUrl/chat/completions',
      );
    }
    if (baseUrl.endsWith('/v1/messages')) return Uri.parse(baseUrl);
    if (baseUrl.endsWith('/v1')) return Uri.parse('$baseUrl/messages');
    return Uri.parse('$baseUrl/v1/messages');
  }

  Map<String, Object> toMap() => {
    'id': id,
    'name': name,
    'apiKind': apiKind.name,
    'presetId': presetId,
    'baseUrl': baseUrl,
    'models': models.map((model) => model.toMap()).toList(),
    'revision': revision,
  };
}

void validateAiKey(String key, String presetId, String address) {
  final uri = Uri.parse(address);
  final preset = aiPreset(presetId);
  final privateDestination = isAiPrivateHost(uri.host);
  if (key.isNotEmpty && uri.scheme != 'https') {
    throw AiFailure(l10n.aiPrivateHttpNoKey);
  }
  if (key.isEmpty && (preset.local || preset.custom && privateDestination)) {
    return;
  }
  if (key.isEmpty ||
      key.length > 8192 ||
      key.contains(RegExp(r'[\s\x00-\x1f\x7f]'))) {
    throw AiFailure(l10n.enterAValidApiKeyWithoutWhitespace);
  }
}

class AiServiceCredentials {
  AiServiceCredentials(this.service, String apiKey) : apiKey = apiKey.trim() {
    validateAiKey(this.apiKey, service.presetId, service.baseUrl);
  }
  final AiServiceProfile service;
  final String apiKey;
  @override
  String toString() => 'AiServiceCredentials(${service.id}, [redacted])';
}

/// The entire catalog is kept in OS secure storage because it contains keys.
class AiCredentialCatalog {
  AiCredentialCatalog({
    required Iterable<AiServiceCredentials> services,
    this.defaultSummaryServiceId,
    this.defaultSummaryModelId,
    this.defaultChatServiceId,
    this.defaultChatModelId,
    this.remoteProcessingConsentVersion = 0,
  }) : services = List.unmodifiable(services) {
    if (this.services.length > aiMaximumServices ||
        this.services.map((value) => value.service.id).toSet().length !=
            this.services.length) {
      throw AiFailure(l10n.invalidServiceCountOrServiceId);
    }
    final modelIds = this.services
        .expand((value) => value.service.models)
        .map((model) => model.id)
        .toList();
    if (modelIds.toSet().length != modelIds.length) {
      throw AiFailure(l10n.modelConfigurationIdsMustBeUniqueAcross);
    }
    if (remoteProcessingConsentVersion < 0 ||
        remoteProcessingConsentVersion > aiRemoteProcessingConsentVersion) {
      throw AiFailure(l10n.invalidConsentVersionExistingSecureDataIs);
    }
  }

  factory AiCredentialCatalog.empty() =>
      AiCredentialCatalog(services: const []);

  final List<AiServiceCredentials> services;
  final String? defaultSummaryServiceId;
  final String? defaultSummaryModelId;
  final String? defaultChatServiceId;
  final String? defaultChatModelId;
  final int remoteProcessingConsentVersion;

  bool get isEmpty => services.isEmpty;
  bool get hasRemoteProcessingConsent =>
      remoteProcessingConsentVersion == aiRemoteProcessingConsentVersion;

  AiCredentialCatalog withRemoteProcessingConsent({required bool granted}) =>
      AiCredentialCatalog(
        services: services,
        defaultSummaryServiceId: defaultSummaryServiceId,
        defaultSummaryModelId: defaultSummaryModelId,
        defaultChatServiceId: defaultChatServiceId,
        defaultChatModelId: defaultChatModelId,
        remoteProcessingConsentVersion: granted
            ? aiRemoteProcessingConsentVersion
            : 0,
      );

  AiModelCatalog get models => AiModelCatalog._(this);

  AiCredentials resolve(
    AiRunKind kind, {
    String? serviceId,
    String? modelProfileId,
  }) {
    final configuration = models.resolve(
      kind,
      serviceId: serviceId,
      modelProfileId: modelProfileId,
    );
    final entry = services.firstWhere(
      (e) => e.service.id == configuration.serviceId,
    );
    return AiCredentials(configuration, entry.apiKey);
  }
}

/// A detached snapshot for settings, model pickers and request previews.
/// Materialize the profiles here so no lazy iterable retains the secure catalog.
class AiModelCatalog {
  AiModelCatalog._(AiCredentialCatalog catalog)
    : services = List<AiServiceProfile>.unmodifiable(
        catalog.services.map((entry) => entry.service),
      ),
      defaultChatServiceId = catalog.defaultChatServiceId,
      defaultChatModelId = catalog.defaultChatModelId,
      defaultSummaryServiceId = catalog.defaultSummaryServiceId,
      defaultSummaryModelId = catalog.defaultSummaryModelId,
      hasRemoteProcessingConsent = catalog.hasRemoteProcessingConsent;

  factory AiModelCatalog.empty() => AiCredentialCatalog.empty().models;

  final List<AiServiceProfile> services;
  final String? defaultChatServiceId;
  final String? defaultChatModelId;
  final String? defaultSummaryServiceId;
  final String? defaultSummaryModelId;
  final bool hasRemoteProcessingConsent;

  (String?, String?) defaults(AiRunKind kind) => kind == AiRunKind.chat
      ? (defaultChatServiceId, defaultChatModelId)
      : (defaultSummaryServiceId, defaultSummaryModelId);

  ({AiServiceProfile service, AiModelProfile model})? findTextModel(
    AiRunKind kind, {
    String? serviceId,
    String? modelProfileId,
  }) {
    final useDefault = serviceId == null && modelProfileId == null;
    final (id, modelId) = useDefault
        ? defaults(kind)
        : (serviceId, modelProfileId);
    for (final service in services) {
      if (service.id != id) continue;
      for (final model in service.textModels) {
        if (model.id == modelId) return (service: service, model: model);
      }
    }
    return null;
  }

  AiConfiguration resolve(
    AiRunKind kind, {
    String? serviceId,
    String? modelProfileId,
  }) {
    final selected = findTextModel(
      kind,
      serviceId: serviceId,
      modelProfileId: modelProfileId,
    );
    if (selected == null) throw AiFailure(l10n.chatChooseAvailableModel);
    return AiConfiguration.fromProfiles(selected.service, selected.model);
  }
}

/// Immutable selected request configuration. Credentials are never serialized here.
class AiConfiguration {
  AiConfiguration({
    required String baseUrl,
    required String model,
    this.outputTokenLimit,
    this.tokenLimitParameter = 'max_tokens',
    this.includeUsage = false,
    this.apiKind = AiApiKind.openAiCompatible,
    this.serviceId = 'legacy-service',
    this.serviceName = 'OpenAI Compatible',
    this.modelProfileId = 'legacy-model',
    String? modelName,
    this.serviceRevision = 1,
    String? presetId,
  }) : presetId = presetId ?? inferAiPreset(baseUrl.trim()),
       baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
       model = model.trim(),
       modelName = (modelName ?? model).trim() {
    final invalid = aiAddressError(this.baseUrl, this.presetId);
    if (invalid != null) throw AiFailure(invalid);
    _validateIdentifier(this.model, l10n.enterAValidModelId);
    _validateIdentifier(this.modelName, l10n.enterAModelDisplayName);
    if ((outputTokenLimit != null && outputTokenLimit! <= 0) ||
        ![
          'max_tokens',
          'max_completion_tokens',
        ].contains(tokenLimitParameter)) {
      throw AiFailure(l10n.theOutputTokenBudgetMustBeA);
    }
    if (apiKind == AiApiKind.anthropic && outputTokenLimit == null) {
      throw AiFailure(l10n.anthropicMessagesRequiresAnOutputTokenBudget);
    }
  }

  factory AiConfiguration.fromProfiles(
    AiServiceProfile service,
    AiModelProfile model,
  ) => AiConfiguration(
    baseUrl: service.baseUrl,
    model: model.modelId,
    outputTokenLimit: model.outputTokenLimit,
    tokenLimitParameter: model.tokenLimitParameter,
    includeUsage: model.includeUsage,
    apiKind: service.apiKind,
    serviceId: service.id,
    serviceName: service.name,
    modelProfileId: model.id,
    modelName: model.name,
    serviceRevision: service.revision,
    presetId: service.presetId,
  );

  factory AiConfiguration.fromMap(Map<String, dynamic> map) => AiConfiguration(
    baseUrl: map['baseUrl'] as String,
    model: map['model'] as String,
    outputTokenLimit: map['outputTokenLimit'] as int?,
    tokenLimitParameter: map['tokenLimitParameter'] as String? ?? 'max_tokens',
    includeUsage: map['includeUsage'] == true,
  );

  final String baseUrl;
  final String model;
  final String modelName;
  final int? outputTokenLimit;
  final String tokenLimitParameter;
  final bool includeUsage;
  final AiApiKind apiKind;
  final String serviceId;
  final String serviceName;
  final String modelProfileId;
  final int serviceRevision;
  final String presetId;

  // Keep the original workspace digest format. A display name cannot identify
  // the wire model, and a profile can be edited without changing its ID.
  late final String chatDestination = sha256
      .convert(
        utf8.encode(
          jsonEncode([
            apiKind.name,
            serviceId,
            modelProfileId,
            endpoint.toString(),
            model,
          ]),
        ),
      )
      .toString();

  Uri get endpoint {
    if (apiKind == AiApiKind.openAiCompatible) {
      return Uri.parse(
        baseUrl.endsWith('/chat/completions')
            ? baseUrl
            : '$baseUrl/chat/completions',
      );
    }
    if (baseUrl.endsWith('/v1/messages')) return Uri.parse(baseUrl);
    if (baseUrl.endsWith('/v1')) return Uri.parse('$baseUrl/messages');
    return Uri.parse('$baseUrl/v1/messages');
  }

  Map<String, Object> toMap() => {
    'baseUrl': baseUrl,
    'model': model,
    'outputTokenLimit': ?outputTokenLimit,
    'tokenLimitParameter': tokenLimitParameter,
    'includeUsage': includeUsage,
  };
}

class AiCredentials {
  AiCredentials(this.configuration, String apiKey) : apiKey = apiKey.trim() {
    validateAiKey(this.apiKey, configuration.presetId, configuration.baseUrl);
  }
  final AiConfiguration configuration;
  final String apiKey;
  @override
  String toString() => 'AiCredentials([redacted])';
}

enum AiSourceLayer {
  original,
  refined,
  partial;

  String label(AppLocalizations strings) => switch (this) {
    original => strings.originalTranscript,
    refined => strings.refinedText,
    partial => strings.refinedTextWithSomeOriginalSegments,
  };

  // Compatibility with callers that only supply the existing display string.
  static final _known = {
    for (final locale in AppLocalizations.supportedLocales)
      for (final layer in values)
        layer.label(lookupAppLocalizations(locale)): layer,
  };
}

/// Input boundary: no native runtime, audio path, platform or playback dependency.
class AiSourceSnapshot {
  AiSourceSnapshot({
    required this.sessionId,
    required this.title,
    required this.text,
    required this.textLayer,
    required this.hasGaps,
    AiSourceLayer? layer,
    this.speakerText,
    this.usesFallbackTitle = false,
    Iterable<AiSourceSegment> segments = const [],
  }) : _layer = layer ?? AiSourceLayer._known[textLayer],
       segments = List.unmodifiable(segments);
  final AiSourceLayer? _layer;
  final String sessionId;
  final String title;
  final String text;
  final String textLayer;
  final bool hasGaps;
  final Map<String, Object?>? speakerText;
  final bool usesFallbackTitle;
  final List<AiSourceSegment> segments;

  late final quoteIndex = AiQuoteIndex(sessionId, title, text, segments);

  // Legacy speaker annotations can retain an exact, timed line which the
  // continuous transcript renders with different punctuation. Chat may cite
  // that single line only if it was actually sent and remains unique.
  AiCitation? chatCitation(String quote) {
    if (quoteIndex.contains(quote)) return quoteIndex.resolve(quote);
    final rows = speakerText?['segments'];
    if (rows is! List) return null;
    final words = rows
        .whereType<Map>()
        .map((row) => row['text'])
        .whereType<String>()
        .where((value) => value.contains(quote))
        .take(2)
        .singleOrNull;
    if (words == null || words.indexOf(quote) != words.lastIndexOf(quote)) {
      return null;
    }
    final row = segments
        .where((s) => s.text.contains(quote))
        .take(2)
        .singleOrNull;
    if (row == null ||
        row.segmentId.isEmpty ||
        row.startSample < 0 ||
        row.text.indexOf(quote) != row.text.lastIndexOf(quote)) {
      return null;
    }
    return AiCitation.fromPassage(sessionId, title, [
      row,
    ], row.text.indexOf(quote));
  }

  bool containsSentQuote(String quote) {
    if (quoteIndex.contains(quote)) return true;
    final speakerSegments = speakerText?['segments'];
    return speakerSegments is List &&
        speakerSegments.any(
          (row) => switch (row) {
            {'text': final String words} => words.contains(quote),
            _ => false,
          },
        );
  }

  Map<String, Object> get payload => {
    'title': title,
    'textLayer': textLayer,
    'hasConfirmedGaps': hasGaps,
    'text': text,
    'speakerText': ?speakerText,
  };
  // Only the local identity changes. The service still receives the original
  // localized payload, and older documents retain their stored digests.
  String get fingerprint => _digest({
    'version': 2,
    'sessionId': sessionId,
    ...payload,
    'title': usesFallbackTitle ? null : title,
    'textLayer': _layer?.name,
    if (_layer == null) 'literalLayer': textLayer,
  });

  // Playback depends on the content, not the editable display name. The
  // actual request and conversation history still use the full fingerprint.
  late final String summaryContentFingerprint = withTitle('').fingerprint;

  String? legacyFingerprint(AppLocalizations strings) {
    final layer = _layer;
    // A user-entered title identical to a fallback cannot be distinguished
    // from the old automatic title in that locale.
    if (layer == null ||
        (!usesFallbackTitle && title == strings.untitledRecording)) {
      return null;
    }
    return fingerprintWithLabels(
      title: usesFallbackTitle ? strings.untitledRecording : title,
      textLayer: layer.label(strings),
    );
  }

  AiSourceSnapshot withTitle(String original) => AiSourceSnapshot(
    sessionId: sessionId,
    title: original,
    text: text,
    textLayer: textLayer,
    layer: _layer,
    hasGaps: hasGaps,
    speakerText: speakerText,
    segments: segments,
  );

  String fingerprintWithLabels({
    required String title,
    required String textLayer,
  }) => _digest({
    'sessionId': sessionId,
    ...payload,
    'title': title,
    'textLayer': textLayer,
  });

  static String _digest(Map<String, Object?> values) =>
      sha256.convert(utf8.encode(jsonEncode(values))).toString();
}

enum AiRunKind { summary, chat }

enum AiRunStatus { running, complete, failed, interrupted }

class AiRun {
  const AiRun({
    required this.id,
    required this.kind,
    required this.status,
    required this.question,
    required this.text,
    required this.sourceFingerprint,
    this.summaryContentFingerprint,
    required this.textLayer,
    required this.hasGaps,
    required this.model,
    required this.endpoint,
    required this.createdAt,
    this.serviceId = 'legacy-service',
    this.modelProfileId = 'legacy-model',
    this.conversationId,
    this.chatDestination,
    this.error,
    this.totalTokens,
    this.promptVersion = aiPromptVersion,
    this.citations = const [],
  });

  factory AiRun.fromMap(
    Map<String, dynamic> map, {
    bool Function(String)? allowsSource,
  }) => AiRun(
    id: map['id'] as String,
    kind: AiRunKind.values.byName(map['kind'] as String),
    status: AiRunStatus.values.byName(map['status'] as String),
    question: map['question'] as String,
    text: map['text'] as String,
    sourceFingerprint: map['sourceFingerprint'] as String,
    summaryContentFingerprint: map['summaryContentFingerprint'] as String?,
    textLayer: map['textLayer'] as String,
    hasGaps: map['hasGaps'] as bool,
    model: map['model'] as String,
    endpoint: map['endpoint'] as String,
    createdAt: DateTime.parse(map['createdAt'] as String),
    serviceId: map['serviceId'] as String? ?? 'legacy-service',
    modelProfileId: map['modelProfileId'] as String? ?? 'legacy-model',
    conversationId: map['conversationId'] as String?,
    chatDestination: map['chatDestination'] as String?,
    error: map['error'] as String?,
    totalTokens: map['totalTokens'] as int?,
    promptVersion: map['promptVersion'] as int? ?? 1,
    citations:
        map['status'] == 'complete' &&
            ((map['kind'] == 'chat' &&
                    (map['promptVersion'] as int? ?? 1) >=
                        aiCitationPromptVersion) ||
                (map['kind'] == 'summary' &&
                    (map['promptVersion'] as int? ?? 1) >=
                        aiSummaryCitationVersion)) &&
            map['citations'] is List
        ? List.unmodifiable(
            (map['citations'] as List)
                .map(AiCitation.tryRead)
                .whereType<AiCitation>()
                .where(
                  (citation) => allowsSource?.call(citation.sessionId) ?? true,
                ),
          )
        : const [],
  );
  final String id;
  final AiRunKind kind;
  final AiRunStatus status;
  final String question;
  final String text;
  final String sourceFingerprint;
  final String? summaryContentFingerprint;
  final String textLayer;
  final bool hasGaps;
  final String model;
  final String endpoint;
  final String serviceId;
  final String modelProfileId;
  final String? conversationId;
  // A retry must use the original wire model, even after switching back to a
  // profile whose display name and endpoint have stayed the same.
  final String? chatDestination;
  final DateTime createdAt;
  final String? error;
  final int? totalTokens;
  final int promptVersion;
  final List<AiCitation> citations;

  // Only explicit failures produced at generation time carry this marker.
  // Never re-evaluate history with a newer classifier.
  static const summaryReviewError = 'Summary needs review';
  bool get needsSummaryReview =>
      kind == AiRunKind.summary &&
      (status == AiRunStatus.failed || status == AiRunStatus.interrupted) &&
      error == summaryReviewError;

  bool matchesChatRoute(AiConfiguration target) =>
      kind == AiRunKind.chat &&
      serviceId == target.serviceId &&
      modelProfileId == target.modelProfileId &&
      endpoint == target.endpoint.toString() &&
      (chatDestination == null || chatDestination == target.chatDestination);

  AiRun withResult({
    required AiRunStatus status,
    required String text,
    String? error,
    int? totalTokens,
    List<AiCitation>? citations,
  }) => AiRun(
    id: id,
    kind: kind,
    status: status,
    question: question,
    text: text,
    sourceFingerprint: sourceFingerprint,
    summaryContentFingerprint: summaryContentFingerprint,
    textLayer: textLayer,
    hasGaps: hasGaps,
    model: model,
    endpoint: endpoint,
    serviceId: serviceId,
    modelProfileId: modelProfileId,
    conversationId: conversationId,
    chatDestination: chatDestination,
    createdAt: createdAt,
    error: error,
    totalTokens: totalTokens,
    promptVersion: promptVersion,
    citations: citations ?? this.citations,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'kind': kind.name,
    'status': status.name,
    'question': question,
    'text': text,
    'sourceFingerprint': sourceFingerprint,
    'summaryContentFingerprint': ?summaryContentFingerprint,
    'textLayer': textLayer,
    'hasGaps': hasGaps,
    'model': model,
    'endpoint': endpoint,
    'serviceId': serviceId,
    'modelProfileId': modelProfileId,
    'conversationId': conversationId,
    'chatDestination': ?chatDestination,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'error': error,
    'totalTokens': totalTokens,
    'promptVersion': promptVersion,
    if (citations.isNotEmpty)
      'citations': citations.map((c) => c.toMap()).toList(),
  };
}

class AiConversation {
  AiConversation({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    Map<String, String> records = const {},
    this.serviceId,
    this.modelProfileId,
    this.draft = '',
    this.sentTarget,
    this.continuationTarget,
  }) : records = Map.unmodifiable(records) {
    if (records.keys.any((key) => key.trim().isEmpty) ||
        (serviceId == null) != (modelProfileId == null)) {
      throw AiFailure(l10n.chatScopeMismatch);
    }
  }

  factory AiConversation.fromMap(Map<String, dynamic> map) => AiConversation(
    id: map['id'] as String,
    title: map['title'] as String,
    createdAt: DateTime.parse(map['createdAt'] as String),
    updatedAt: DateTime.parse(map['updatedAt'] as String),
    records: Map<String, String>.from(map['records'] as Map? ?? const {}),
    serviceId: map['serviceId'] as String?,
    modelProfileId: map['modelProfileId'] as String?,
    draft: map['draft'] as String? ?? '',
    sentTarget: map['sentTarget'] as String?,
    continuationTarget: map['continuationTarget'] as String?,
  );
  final String id, title, draft;
  final DateTime createdAt, updatedAt;
  final Map<String, String> records;
  List<String> get recordIds => List.unmodifiable(records.keys);
  String? get recordId => records.length == 1 ? records.keys.single : null;
  String? get recordTitle => records.length == 1 ? records.values.single : null;
  final String? serviceId, modelProfileId;
  // Older recording chats have no verifiable destination. Keep them readable
  // without assigning their history to the next service the user selects.
  final String? sentTarget;

  // Only a model picker action can continue a bound chat across destinations.
  // Keep this separate from the last actual send, including across restarts.
  final String? continuationTarget;

  bool targets(AiConfiguration config) {
    if (sentTarget == null) return false;
    // Following the default has no saved IDs. Pin the exact default that was
    // shown in the picker so a later settings change cannot inherit history.
    if (serviceId == null) return continuationTarget == config.chatDestination;
    return serviceId == config.serviceId &&
        modelProfileId == config.modelProfileId &&
        (continuationTarget ?? sentTarget) == config.chatDestination;
  }

  bool canRetry(AiRun run, AiConfiguration config) =>
      run.conversationId == id &&
      run.error != null &&
      targets(config) &&
      (run.chatDestination != null || continuationTarget == null) &&
      run.matchesChatRoute(config);

  AiConversation copyWith({
    String? title,
    DateTime? updatedAt,
    String? draft,
    String? sentTarget,
    String? serviceId,
    String? modelProfileId,
  }) => AiConversation(
    id: id,
    title: title ?? this.title,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    records: records,
    draft: draft ?? this.draft,
    sentTarget: sentTarget ?? this.sentTarget,
    continuationTarget: continuationTarget,
    serviceId: serviceId ?? this.serviceId,
    modelProfileId: modelProfileId ?? this.modelProfileId,
  );
  Map<String, Object> toMap() => {
    'id': id,
    'title': title,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    if (records.isNotEmpty) 'records': records,
    'serviceId': ?serviceId,
    'modelProfileId': ?modelProfileId,
    if (draft.isNotEmpty) 'draft': draft,
    'sentTarget': ?sentTarget,
    'continuationTarget': ?continuationTarget,
  };
}

class AiConsentGrant {
  const AiConsentGrant({
    required this.serviceId,
    required this.serviceRevision,
    required this.grantedAt,
    this.scopeVersion = 1,
  });
  factory AiConsentGrant.fromMap(Map<String, dynamic> map) => AiConsentGrant(
    serviceId: map['serviceId'] as String,
    serviceRevision: map['serviceRevision'] as int,
    grantedAt: DateTime.parse(map['grantedAt'] as String),
    scopeVersion: map['scopeVersion'] as int? ?? 1,
  );
  final String serviceId;
  final int serviceRevision;
  final DateTime grantedAt;
  final int scopeVersion;
  Map<String, Object> toMap() => {
    'serviceId': serviceId,
    'serviceRevision': serviceRevision,
    'grantedAt': grantedAt.toUtc().toIso8601String(),
    'scopeVersion': scopeVersion,
  };
}

class AiDocument {
  AiDocument(
    this.sessionId,
    Iterable<AiRun> runs, {
    Iterable<AiConversation> conversations = const [],
    Iterable<AiConsentGrant> consentGrants = const [],
  }) : runs = List.unmodifiable(runs),
       conversations = List.unmodifiable(conversations),
       consentGrants = List.unmodifiable(consentGrants);

  factory AiDocument.fromMap(Map<String, dynamic> map, String sessionId) {
    final schemaVersion = map['schemaVersion'];
    if (![1, 2].contains(schemaVersion) || map['sessionId'] != sessionId) {
      throw AiFailure(l10n.theAiDataVersionOrRecordingDoes);
    }
    var conversations = <AiConversation>[];
    var grants = <AiConsentGrant>[];
    if (schemaVersion == 2) {
      conversations = (map['conversations'] as List? ?? const [])
          .map(
            (value) =>
                AiConversation.fromMap(Map<String, dynamic>.from(value as Map)),
          )
          .toList();
      grants = (map['consentGrants'] as List? ?? const [])
          .map(
            (value) =>
                AiConsentGrant.fromMap(Map<String, dynamic>.from(value as Map)),
          )
          .toList();
    }
    final scopes = {for (final c in conversations) c.id: c.records};
    var runs = (map['runs'] as List).map((raw) {
      final run = Map<String, dynamic>.from(raw as Map);
      return AiRun.fromMap(
        run,
        allowsSource: (id) => sessionId == aiChatWorkspaceId
            ? scopes[run['conversationId']]?.containsKey(id) == true
            : id == sessionId,
      );
    }).toList();
    if (schemaVersion == 1 && runs.any((run) => run.kind == AiRunKind.chat)) {
      final chatRuns = runs.where((run) => run.kind == AiRunKind.chat).toList();
      const legacyId = 'legacy-conversation';
      conversations = [
        AiConversation(
          id: legacyId,
          title: l10n.previousConversation,
          createdAt: chatRuns.first.createdAt,
          updatedAt: chatRuns.last.createdAt,
        ),
      ];
      runs = runs
          .map(
            (run) => run.kind == AiRunKind.chat
                ? AiRun(
                    id: run.id,
                    kind: run.kind,
                    status: run.status,
                    question: run.question,
                    text: run.text,
                    sourceFingerprint: run.sourceFingerprint,
                    textLayer: run.textLayer,
                    hasGaps: run.hasGaps,
                    model: run.model,
                    endpoint: run.endpoint,
                    serviceId: run.serviceId,
                    modelProfileId: run.modelProfileId,
                    conversationId: legacyId,
                    createdAt: run.createdAt,
                    error: run.error,
                    totalTokens: run.totalTokens,
                    promptVersion: run.promptVersion,
                  )
                : run,
          )
          .toList();
    }
    final document = AiDocument(
      sessionId,
      runs,
      conversations: conversations,
      consentGrants: grants,
    );
    document._validate();
    return document;
  }

  final String sessionId;
  final List<AiRun> runs;
  final List<AiConversation> conversations;
  final List<AiConsentGrant> consentGrants;

  void _validate() {
    if (runs.length > 200 ||
        conversations.length > aiMaximumConversations ||
        runs.map((run) => run.id).toSet().length != runs.length ||
        conversations.map((value) => value.id).toSet().length !=
            conversations.length ||
        runs.any(
          (run) =>
              run.text.length > aiMaximumOutputCharacters ||
              run.question.length > 4000 ||
              (run.kind == AiRunKind.chat &&
                  run.conversationId != null &&
                  !conversations.any(
                    (value) => value.id == run.conversationId,
                  )),
        )) {
      throw AiFailure(l10n.aiDataExceedsTheSafetyLimitExisting);
    }
  }

  Map<String, Object> toMap() => {
    'schemaVersion': 2,
    'sessionId': sessionId,
    'runs': runs.map((run) => run.toMap()).toList(),
    'conversations': conversations.map((value) => value.toMap()).toList(),
    'consentGrants': consentGrants.map((value) => value.toMap()).toList(),
  };
}

String newAiId() => List.generate(
  16,
  (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();
