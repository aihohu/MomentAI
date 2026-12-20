import '../core/ai/ai_models.dart';
import '../l10n/app_localization.dart';

/// Local history is independent of the selected model. The session engine
/// decides which of these turns are eligible for the next outgoing request.
extension AiChatHistory on AiDocument {
  AiConversation? conversationById(String? id) =>
      conversations.where((chat) => chat.id == id).firstOrNull;

  List<AiRun> chatTurnsFor(String? id) => runs
      .where((run) => run.kind == AiRunKind.chat && run.conversationId == id)
      .toList();

  List<AiConversation> get recentConversations =>
      [...conversations]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
}

/// A picker item contains public model metadata only.
class AiChatModelOption {
  const AiChatModelOption(this.service, this.model);

  static AiChatModelOption? selected(
    AiModelCatalog catalog,
    AiRunKind kind, {
    String? serviceId,
    String? modelProfileId,
  }) {
    final option = catalog.findTextModel(
      kind,
      serviceId: serviceId,
      modelProfileId: modelProfileId,
    );
    return option == null
        ? null
        : AiChatModelOption(option.service, option.model);
  }

  final AiServiceProfile service;
  final AiModelProfile model;
  String get serviceId => service.id;
  String get serviceName => service.name;
  String get label => '$serviceName · ${model.name}';
  AiConfiguration get configuration =>
      AiConfiguration.fromProfiles(service, model);

  String describeFailure(String message) {
    if (message != l10n.chatTargetChanged) return message;
    final host = Uri.parse(service.baseUrl).host;
    return '$message\n$serviceName · ${model.name} · $host';
  }

  bool canRetry(AiConversation? chat, AiRun run) {
    if (run.error == null || chat == null) return false;
    try {
      return chat.canRetry(run, configuration);
    } on AiFailure {
      // Keep local answers readable if the saved configuration is unusable.
      return false;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is AiChatModelOption &&
      other.serviceId == serviceId &&
      other.model.id == model.id;

  @override
  int get hashCode => Object.hash(serviceId, model.id);
}

List<AiChatModelOption> aiChatModelOptions(AiModelCatalog catalog) => [
  for (final service in catalog.services)
    for (final model in service.textModels) AiChatModelOption(service, model),
];
