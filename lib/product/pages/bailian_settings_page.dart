import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/ai/ai_models.dart' show AiModelCapabilities;
import '../../core/asr/bailian_settings.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/dialog_destructive_action.dart';
import '../widgets/model_capability_panel.dart';
import '../widgets/settings_navigation_row.dart';

enum _AccountIssue implements Exception { duplicateModel, incompatibleRegion }

Future<BailianLanguage?> showBailianLanguagePicker(
  BuildContext context,
  BailianLanguage selected,
) {
  final s = context.strings;
  return showPreferencePicker(
    context,
    title: s.liveLanguage,
    keyPrefix: 'live-language',
    options: BailianLanguage.values,
    selected: selected,
    label: (language) => bailianLanguageLabel(language, s),
    showClose: true,
  );
}

/// Keep the language next to the model name so the use case stays visible.
class BailianModelTitle extends StatelessWidget {
  const BailianModelTitle({
    super.key,
    required this.modelId,
    required this.language,
    this.alias = '',
  });

  final String modelId;
  final BailianLanguage language;
  final String alias;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final name = Text(bailianModelLabel(modelId, s, alias: alias));
    if (modelId != bailianParaformerModel) return name;
    return OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      spacing: ProductMetrics.inlineGap,
      children: [
        name,
        Text(
          bailianLanguageLabel(language, s),
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: context.productColors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class BailianSettingsPage extends StatefulWidget {
  const BailianSettingsPage({
    super.key,
    required this.settings,
    this.connectionOnly = false,
    this.newAccount = false,
    this.account,
    this.modelOnly = false,
    this.model,
    this.onDelete,
  });
  final BailianSettings settings;
  final bool connectionOnly, newAccount, modelOnly;
  final BailianAccount? account;
  final BailianSpeechModel? model;
  final Future<bool> Function()? onDelete;
  @override
  State<BailianSettingsPage> createState() => _BailianSettingsPageState();
}

class _BailianSettingsPageState extends State<BailianSettingsPage> {
  late final owner = widget.newAccount
      ? null
      : widget.account ?? widget.settings.selectedAccount;
  late final member =
      widget.model ??
      (widget.modelOnly
          ? null
          : owner?.models
                    .where((m) => m.id == widget.settings.connection?.profileId)
                    .firstOrNull ??
                owner?.models.firstOrNull);
  late final accountName = TextEditingController(text: owner?.name ?? '');
  late final modelName = TextEditingController(text: member?.name ?? '');
  late final accountId = owner?.id ?? BailianSettings.newId();
  late final memberId = member?.id ?? BailianSettings.newId();
  bool get editingModel =>
      widget.modelOnly || owner == null || widget.account == null;
  late bool cloud = widget.connectionOnly || widget.settings.enabled;
  late final address = TextEditingController(
    text: owner?.endpoint.toString() ?? defaultBailianEndpoint,
  );
  final keyField = TextEditingController();
  final form = GlobalKey<FormState>();
  bool saving = false;
  bool _allowExit = false;
  bool _checkingExit = false;
  late final _initialAddress = address.text;
  late final _initialModel =
      member?.modelId ??
      (owner == null
          ? bailianModel
          : BailianEndpointInfo.parse(owner!.endpoint.toString())!
                    .supportedModelIds
                    .where((id) => !owner!.models.any((m) => m.modelId == id))
                    .firstOrNull ??
                bailianModel);
  late String? modelId = _initialModel;
  late BailianLanguage language = member?.language ?? BailianLanguage.auto;
  Uri? _typedKeyEndpoint;

  Future<void> _selectModel(String? value) async {
    final previous = modelId;
    setState(() => modelId = value);
    if (value != bailianParaformerModel) return;
    final selected = await showBailianLanguagePicker(context, language);
    if (!mounted) return;
    setState(() {
      if (selected == null) {
        modelId = previous;
      } else {
        language = selected;
      }
    });
  }

  void _addressChanged(String value) {
    final info = BailianEndpointInfo.parse(value);
    setState(() {
      if (keyField.text.isNotEmpty && _typedKeyEndpoint != info?.endpoint) {
        keyField.clear();
        _typedKeyEndpoint = null;
      }
      if (info != null && !info.supportedModelIds.contains(modelId)) {
        modelId = null;
      }
      error = null;
    });
  }

  @override
  void initState() {
    super.initState();
    owner;
    member;
    _initialAddress;
  }

  Future<void> _discard() async {
    if (_checkingExit || saving) return;
    _checkingExit = true;
    final s = context.strings;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(s.svcSaveChangesTitle),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.svcKeepEditing),
          ),
          DialogDestructiveAction(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.svcDiscard),
          ),
        ],
      ),
    );
    _checkingExit = false;
    if (yes == true && mounted) {
      setState(() => _allowExit = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.pop(context);
      });
    }
  }

  String? error;

  @override
  void dispose() {
    accountName.dispose();
    modelName.dispose();
    address.dispose();
    keyField.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (saving || !form.currentState!.validate()) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final endpoint = bailianEndpoint(address.text);
      if (!cloud) {
        await widget.settings.save(useCloud: false);
      } else {
        final members = [...?owner?.models];
        if (editingModel) {
          final updated = BailianSpeechModel(
            memberId,
            modelId!,
            modelName.text.trim(),
            language: language,
          );
          if (members.any(
            (m) =>
                m.id != memberId &&
                m.modelId == updated.modelId &&
                m.displayName == updated.displayName,
          )) {
            throw _AccountIssue.duplicateModel;
          }
          final index = members.indexWhere((m) => m.id == memberId);
          if (index < 0) {
            members.add(updated);
          } else {
            members[index] = updated;
          }
        }
        final info = BailianEndpointInfo.parse(address.text)!;
        if (members.any((m) => !info.supportedModelIds.contains(m.modelId))) {
          throw _AccountIssue.incompatibleRegion;
        }
        final credential =
            keyField.text.trim().isEmpty && owner?.endpoint == endpoint
            ? owner!.key
            : keyField.text.trim();
        final account = BailianAccount(
          accountId,
          accountName.text.trim(),
          endpoint!,
          credential,
          members,
        );
        await widget.settings.storeAccount(
          account,
          previous: owner,
          useCloud: widget.connectionOnly ? null : true,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = switch (e) {
            BailianConfirmationChanged() => l10n.aiConnectionChanged,
            _AccountIssue.duplicateModel => l10n.svcDuplicateModel,
            _AccountIssue.incompatibleRegion => l10n.bailianRegionModelConflict,
            _ => l10n.speechStorageError,
          };
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final info = BailianEndpointInfo.parse(address.text);
    final endpoint = info?.endpoint;
    final existing = owner;
    final reuse = existing != null && existing.endpoint == endpoint;
    return PopScope(
      canPop:
          !widget.connectionOnly ||
          _allowExit ||
          !saving &&
              address.text == _initialAddress &&
              modelId == _initialModel &&
              (modelId != bailianParaformerModel ||
                  language == (member?.language ?? BailianLanguage.auto)) &&
              keyField.text.isEmpty &&
              accountName.text == (owner?.name ?? '') &&
              modelName.text == (member?.name ?? ''),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _discard();
      },
      child: Scaffold(
        appBar: settingsAppBar(
          context,
          widget.modelOnly
              ? (member == null ? s.addModel : s.editModel)
              : widget.connectionOnly
              ? s.svcSpeechConnection
              : s.liveSpeechDefault,
          actions: [
            if (widget.onDelete != null)
              PopupMenuButton<String>(
                key: const Key('speech-model-actions'),
                enabled: !saving,
                onSelected: (_) async {
                  if (await widget.onDelete!() && context.mounted) {
                    Navigator.pop(context, true);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'remove', child: Text(s.deleteModel)),
                ],
              ),
          ],
        ),
        bottomNavigationBar: SettingsFormFooter(
          message: error == null
              ? null
              : Semantics(
                  liveRegion: true,
                  child: Text(
                    error!,
                    style: TextStyle(color: context.productColors.error),
                  ),
                ),
          action: FilledButton(
            onPressed: saving ? null : save,
            child: Text(s.save),
          ),
        ),
        body: SettingsFormBody(
          child: Form(
            key: form,
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                if (!widget.connectionOnly)
                  for (final option in [false, true])
                    ListTile(
                      title: Text(option ? s.bailianSpeech : s.onDeviceSpeech),
                      trailing: cloud == option
                          ? const Icon(Icons.check_rounded)
                          : null,
                      selected: cloud == option,
                      enabled: !saving,
                      onTap: () => setState(() {
                        cloud = option;
                        error = null;
                      }),
                    ),
                if (cloud) ...[
                  if (!widget.connectionOnly)
                    const SizedBox(height: ProductMetrics.gutter),
                  if (widget.modelOnly)
                    SettingsGroup(
                      title: s.svcSpeechConnection,
                      children: [
                        ListTile(
                          title: Text(owner!.displayName),
                          subtitle: Text(owner!.endpoint.toString()),
                        ),
                      ],
                    )
                  else ...[
                    TextFormField(
                      key: const Key('speech-endpoint'),
                      controller: address,
                      enabled: !saving,
                      keyboardType: TextInputType.url,
                      maxLines: 3,
                      minLines: 1,
                      textInputAction: TextInputAction.done,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(labelText: s.speechEndpoint),
                      onChanged: _addressChanged,
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      validator: (_) =>
                          endpoint == null ? s.invalidSpeechEndpoint : null,
                    ),
                    if (info != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          bailianAddressLabel(info, s),
                          key: const Key('bailian-address-scope'),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: context.productColors.onSurfaceVariant,
                              ),
                        ),
                      ),
                    const SizedBox(height: 16),
                    TextFormField(
                      key: const Key('speech-key'),
                      controller: keyField,
                      onChanged: (_) =>
                          setState(() => _typedKeyEndpoint = endpoint),
                      enabled: !saving && info != null,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: 'API Key',
                        helperText: reuse ? s.speechKeySaved : null,
                      ),
                      validator: (value) {
                        final key = value?.trim() ?? '';
                        return (key.isEmpty && !reuse) ||
                                RegExp(r'\s').hasMatch(key)
                            ? s.enterSpeechKey
                            : null;
                      },
                    ),
                    if (widget.newAccount || widget.account != null) ...[
                      const SizedBox(height: ProductMetrics.gutter),
                      TextField(
                        key: const Key('speech-account-alias'),
                        controller: accountName,
                        enabled: !saving,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: s.svcConnectionAlias,
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: ProductMetrics.groupGap),
                  if (editingModel) ...[
                    if (widget.newAccount) ...[
                      SettingsSectionTitle(title: s.svcModelGroup),
                      const SizedBox(height: ProductMetrics.itemGap),
                    ],
                    DropdownButtonFormField<String>(
                      key: ValueKey(
                        'bailian-model-${info?.region.name}-${modelId ?? "none"}',
                      ),
                      initialValue: info == null ? null : modelId,
                      isExpanded: true,
                      isDense: false,
                      itemHeight: null,
                      style: Theme.of(context).textTheme.titleMedium,
                      decoration: InputDecoration(
                        labelText: s.bailianLiveModel,
                      ),
                      items: [
                        for (final id
                            in info?.supportedModelIds ?? const <String>[])
                          DropdownMenuItem(
                            value: id,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: ProductMetrics.inlineGap,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  BailianModelTitle(
                                    modelId: id,
                                    language: language,
                                  ),
                                  Text(
                                    bailianModelHint(id, s),
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: context
                                              .productColors
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                  Text(
                                    id,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: context
                                              .productColors
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                      onChanged: saving || info == null ? null : _selectModel,
                      validator: (value) =>
                          info == null || info.supportedModelIds.contains(value)
                          ? null
                          : s.bailianChooseModel,
                    ),
                    if (widget.modelOnly || widget.newAccount) ...[
                      const SizedBox(height: ProductMetrics.gutter),
                      TextField(
                        key: const Key('speech-model-alias'),
                        controller: modelName,
                        enabled: !saving,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(labelText: s.svcAlias),
                      ),
                    ],
                    const SizedBox(height: ProductMetrics.gutter),
                  ],
                  Text(
                    s.speechCloudScope,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: context.productColors.onSurfaceVariant,
                    ),
                  ),
                  if (!widget.newAccount &&
                      widget.settings.hasRememberedConsent &&
                      owner?.id == widget.settings.selectedAccount?.id &&
                      (!widget.modelOnly ||
                          memberId == widget.settings.connection?.profileId))
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: saving
                            ? null
                            : () async {
                                try {
                                  await widget.settings.resetRecordingConsent();
                                  if (mounted) setState(() {});
                                } catch (_) {
                                  if (mounted) {
                                    setState(
                                      () => error = s.speechReminderSaveFailed,
                                    );
                                  }
                                }
                              },
                        child: Text(s.speechRestoreConsent),
                      ),
                    ),
                  if (editingModel &&
                      info != null &&
                      info.supportedModelIds.contains(modelId)) ...[
                    const SizedBox(height: ProductMetrics.gutter),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(s.modelDetailsLabel),
                      children: [
                        SelectableText(modelId!),
                        const ModelCapabilityPanel(
                          AiModelCapabilities.realtime,
                        ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
