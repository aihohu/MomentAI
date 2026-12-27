import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_presets.dart';
import '../../core/asr/bailian_settings.dart';
import '../../core/asr/post_transcription.dart';
import '../../core/models/local_model_manager.dart';
import '../../core/models/local_model_manifest.dart';
import '../../l10n/app_localization.dart';
import '../ai_services.dart';
import '../app_coordinator.dart';
import '../post_recording_ai_preference.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/model_capability_panel.dart';
import '../widgets/settings_navigation_row.dart';
import 'ai_settings_page.dart';
import 'bailian_settings_page.dart';
import 'local_models_page.dart';

class SettingsAiSection extends StatefulWidget {
  const SettingsAiSection({
    super.key,
    this.services,
    required this.coordinator,
    required this.active,
    this.manager,
    this.postPreference,
    this.postRecordingAiPreference,
    required this.openLocalModels,
  });

  final AiServices? services;
  final AppCoordinator coordinator;
  final bool active;
  final LocalModelManager? manager;
  final PostLanguagePreference? postPreference;
  final PostRecordingAiPreference? postRecordingAiPreference;
  final Future<void> Function() openLocalModels;

  @override
  State<SettingsAiSection> createState() => _SettingsAiSectionState();
}

class _SettingsAiSectionState extends State<SettingsAiSection> {
  late AiServices _services;
  List<AiServiceProfile> _profiles = const [];
  (String?, String?) _summary = (null, null), _chat = (null, null);
  bool _readFailed = false, _loaded = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _bindServices();
  }

  void _bindServices() {
    _services =
        widget.services ??
        AiServices.platform(
          speechSettings: widget.coordinator.bailian?.settings,
        );
    _services.changes.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(SettingsAiSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.services != widget.services) {
      _services.changes.removeListener(_changed);
      _loaded = false;
      _bindServices();
    } else if (!oldWidget.active && widget.active) {
      _changed();
    }
  }

  void _changed() {
    if (widget.active) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    try {
      final catalog = await _services.readModels();
      if (!mounted || revision != _revision) return;
      setState(() {
        _profiles = catalog.services;
        _summary = catalog.defaults(AiRunKind.summary);
        _chat = catalog.defaults(AiRunKind.chat);
        _readFailed = false;
        _loaded = true;
      });
    } catch (_) {
      if (mounted && revision == _revision) setState(() => _readFailed = true);
    }
  }

  @override
  void dispose() {
    _services.changes.removeListener(_changed);
    super.dispose();
  }

  Future<void> _openServices([AiServicePurpose? purpose]) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AiSettingsPage(
          services: _services,
          bailian: widget.coordinator.bailian?.settings,
          initialPurpose: purpose,
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  String? _status(AiServiceProfile profile) => switch (_services.availability(
    profile.presetId,
    baseUrl: profile.baseUrl,
  )) {
    AiServiceAvailability.available => null,
    AiServiceAvailability.restricted => l10n.svcRestricted,
    AiServiceAvailability.unknown => l10n.svcUnknown,
  };

  String _defaultLabel((String?, String?) selected) {
    if (_readFailed) return l10n.settingsReadModelsError;
    if (!_loaded) return l10n.loading;
    for (final profile in _profiles.where((p) => p.id == selected.$1)) {
      for (final model in profile.models.where((m) => m.id == selected.$2)) {
        return [
          model.name,
          if (!profile.allowsText(model)) l10n.capUnavailableText,
          ?_status(profile),
        ].join(' · ');
      }
    }
    return l10n.notSet;
  }

  Future<void> _openSummaryPreferences() async {
    final preference = widget.postRecordingAiPreference;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (page) => Scaffold(
          appBar: settingsAppBar(page, page.strings.aiSummary),
          body: SettingsBody(
            child: StatefulBuilder(
              builder: (page, update) => ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: ProductMetrics.gutter,
                  vertical: ProductMetrics.itemGap,
                ),
                children: [
                  SettingsGroup(
                    indent: SettingsGroup.labelInset,
                    children: [
                      SettingsNavigationRow(
                        key: const Key('settings-summary-model'),
                        title: l10n.pickSummaryModel,
                        icon: Icons.description_outlined,
                        value: _defaultLabel(_summary),
                        onTap: () async {
                          await _pickText(AiRunKind.summary);
                          if (!mounted || !page.mounted) return;
                          await _refresh();
                          if (page.mounted) update(() {});
                        },
                      ),
                      if (preference != null)
                        ListenableBuilder(
                          listenable: preference,
                          builder: (context, _) => SettingsSwitchRow(
                            key: const Key('settings-recording-ai-auto'),
                            icon: Icons.auto_awesome_outlined,
                            title: l10n.postAiAutomaticTitle,
                            value: preference.automatic,
                            onChanged: (enabled) async {
                              try {
                                await preference.setAutomatic(enabled);
                              } catch (_) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(l10n.postAiPreferenceError),
                                    ),
                                  );
                                }
                              }
                            },
                          ),
                        ),
                    ],
                  ),
                  if (preference != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: ProductMetrics.itemGap,
                        vertical: ProductMetrics.inlineGap,
                      ),
                      child: Text(
                        l10n.postAiAutomaticHint,
                        style: Theme.of(page).textTheme.bodySmall?.copyWith(
                          color: page.productColors.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickText(AiRunKind kind) async {
    await _refresh();
    if (!mounted || _readFailed) return;
    bool saving = false;
    String? error;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) {
          final selected = kind == AiRunKind.summary ? _summary : _chat;
          Future<void> choose(String? service, String? model) async {
            if (saving) return;
            update(() {
              saving = true;
              error = null;
            });
            try {
              await _services.setDefault(
                kind,
                serviceId: service,
                modelProfileId: model,
              );
              if (sheet.mounted) Navigator.pop(sheet);
            } catch (e) {
              if (sheet.mounted) {
                update(() {
                  error = e is AiFailure
                      ? e.message
                      : l10n.operationFailedTryAgain;
                  saving = false;
                });
              }
            }
          }

          return SettingsSheetBody(
            title: kind == AiRunKind.summary
                ? l10n.pickSummaryModel
                : l10n.pickChatModel,
            children: [
              for (final profile in _profiles)
                for (final model in profile.textModels)
                  ListTile(
                    key: ValueKey('default-choice-${profile.id}-${model.id}'),
                    title: Text(model.name),
                    subtitle: Text(
                      [
                        if (model.name != model.modelId) model.modelId,
                        profile.name,
                        capabilityLabel(profile.capabilitiesFor(model), l10n),
                        ?_status(profile),
                      ].join(' · '),
                    ),
                    selected: (profile.id, model.id) == selected,
                    trailing: (profile.id, model.id) == selected
                        ? const Icon(Icons.check_rounded)
                        : null,
                    enabled: !saving && _status(profile) == null,
                    onTap: () => choose(profile.id, model.id),
                  ),
              ListTile(
                key: const Key('default-choice-none'),
                title: Text(l10n.notSet),
                selected: selected.$2 == null,
                trailing: selected.$2 == null
                    ? const Icon(Icons.check_rounded)
                    : null,
                enabled: !saving,
                onTap: () => choose(null, null),
              ),
              ListTile(
                key: const Key('default-add-text'),
                leading: const Icon(Icons.add),
                title: Text(l10n.settingsAddTextService),
                enabled: !saving,
                onTap: () async {
                  await _openServices(AiServicePurpose.text);
                  if (sheet.mounted) update(() {});
                },
              ),
              if (error != null) _PickerError(error!),
            ],
          );
        },
      ),
    );
  }

  String get _localId =>
      widget.manager?.snapshot.activeRealtimeModelId ??
      widget.coordinator.system.modelId;
  LocalModelManifest? _liveManifest(String id) =>
      widget.manager?.snapshot.stateFor(id)?.manifest ??
      OfficialLocalModelCatalog.models
          .where((model) => model.id == id)
          .firstOrNull;

  String get _localDefaultLabel {
    final snapshot = widget.manager?.snapshot;
    if (snapshot != null &&
        snapshot.initialized &&
        snapshot.stateFor(_localId)?.installed != true) {
      return l10n.localModelFilesUnavailable;
    }
    return _liveManifest(_localId)?.name ?? productModelName(_localId);
  }

  Widget _localOption(
    String id, {
    required bool selected,
    required bool needsRepair,
    VoidCallback? onTap,
  }) {
    final model = _liveManifest(id);
    final name = model?.name ?? productModelName(id);
    final detail = [
      if (model == null)
        id
      else ...[
        if (model.bundled) l10n.settingsBundledModel,
        if (needsRepair) l10n.localModelFilesUnavailable,
        if (needsRepair) l10n.recordModelRepair,
        ...model.languages.where((language) => !name.contains(language)),
      ],
    ].join(' · ');
    return ListTile(
      key: ValueKey('live-model-$id'),
      titleAlignment: detail.isEmpty ? null : ListTileTitleAlignment.top,
      title: Text(name),
      subtitle: detail.isEmpty ? null : Text(detail),
      trailing: needsRepair
          ? const Icon(Icons.chevron_right_rounded)
          : selected
          ? const Icon(Icons.check_rounded)
          : null,
      selected: selected && !needsRepair,
      enabled: onTap != null,
      onTap: onTap,
    );
  }

  BailianSettings? get _speech => widget.coordinator.bailian?.settings;
  bool get _speechBusy =>
      widget.coordinator.hasActiveCapture ||
      widget.coordinator.isBusy ||
      (widget.manager?.hasOperation ?? false);

  Future<void> _pickLive() async {
    bool saving = false;
    String? error;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) {
          final speech = _speech;
          final snapshot = widget.manager?.snapshot;
          bool needsRepair(String id) =>
              snapshot != null &&
              snapshot.initialized &&
              snapshot.stateFor(id)?.installed != true;
          final localIds = <String>{
            if (_localId.isNotEmpty) _localId,
            for (final state
                in snapshot?.models ?? const <LocalModelInstallState>[])
              if (state.installed &&
                  state.manifest.kind == LocalModelKind.realtime)
                state.manifest.id,
          };
          Future<void> manageLocal() async {
            await widget.openLocalModels();
            if (sheet.mounted) update(() => error = null);
          }

          Future<void> savePreference(Future<void> Function() write) async {
            if (speech == null || saving || _speechBusy) return;
            update(() {
              saving = true;
              error = null;
            });
            try {
              await write();
            } catch (_) {
              error = l10n.speechStorageError;
            } finally {
              if (sheet.mounted) update(() => saving = false);
            }
          }

          Future<void> choose({
            String? localModel,
            BailianAccount? account,
            BailianSpeechModel? cloudModel,
          }) async {
            if (saving || _speechBusy) return;
            BailianLanguage? language;
            if (cloudModel != null &&
                cloudModel.modelId == bailianParaformerModel) {
              language = await showBailianLanguagePicker(
                context,
                cloudModel.language,
              );
              if (language == null ||
                  !sheet.mounted ||
                  !mounted ||
                  ModalRoute.of(sheet)?.isCurrent != true ||
                  speech != _speech ||
                  saving ||
                  _speechBusy) {
                return;
              }
            }
            update(() {
              saving = true;
              error = null;
            });
            final previous = _localId;
            bool switched = false;
            try {
              if (localModel != null && widget.manager != null) {
                // The selected ID survives a missing or damaged download. Verify
                // it even when returning from the cloud to the very same ID.
                await widget.manager!.activateRealtime(localModel);
                switched = localModel != previous;
              }
              if (speech != null && cloudModel != null && account != null) {
                await speech.selectModel(
                  account,
                  cloudModel,
                  language: language,
                );
              } else if (speech?.enabled == true) {
                await speech!.save(useCloud: false);
              }
              if (!sheet.mounted) return;
              if (language != null) {
                // The nested picker already closed. Refresh the parent in place.
                update(() => saving = false);
              } else if (ModalRoute.of(sheet)?.isCurrent == true) {
                Navigator.pop(sheet);
              }
            } catch (failure) {
              if (switched) {
                try {
                  await widget.manager!.activateRealtime(previous);
                } catch (_) {
                  // The model manager exposes its persisted active model and recovery state.
                }
              }
              if (sheet.mounted) {
                update(() {
                  saving = false;
                  error = failure is LocalModelOperationException
                      ? localModelFailureMessage(failure)
                      : l10n.operationFailedTryAgain;
                });
              }
            }
          }

          return SettingsSheetBody(
            title: l10n.liveTranscription,
            showClose: true,
            children: [
              _GroupHeading(l10n.settingsLocalLiveModels),
              for (final id in localIds)
                _localOption(
                  id,
                  selected: speech?.enabled != true && id == _localId,
                  needsRepair: needsRepair(id),
                  onTap: saving || _speechBusy || snapshot?.initialized == false
                      ? null
                      : needsRepair(id)
                      ? manageLocal
                      : () => choose(localModel: id),
                ),
              ListTile(
                leading: const Icon(Icons.memory_outlined),
                title: Text(l10n.settingsManageSpeechModels),
                enabled: !saving,
                onTap: manageLocal,
              ),
              if (speech != null) ...[
                const Divider(height: ProductMetrics.gutter),
                _GroupHeading(l10n.settingsCloudLiveModels),
                if (speech.accounts.isNotEmpty)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: ProductMetrics.compactGap,
                      bottom: ProductMetrics.inlineGap,
                    ),
                    child: Text(
                      l10n.liveCloudHint,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: context.productColors.onSurfaceVariant,
                      ),
                    ),
                  ),
                for (final account in speech.accounts) ...[
                  if (speech.accounts.length > 1 || account.name.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: ProductMetrics.compactGap,
                      ),
                      child: Material(
                        color: context.productColors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(
                          ProductMetrics.controlRadius,
                        ),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: ProductMetrics.itemGap,
                          ),
                          title: Semantics(
                            header: true,
                            child: Text(speech.accountLabel(account)),
                          ),
                          subtitle: Text(
                            bailianAddressLabel(
                              BailianEndpointInfo.parse(
                                account.endpoint.toString(),
                              )!,
                              l10n,
                            ),
                          ),
                        ),
                      ),
                    ),
                  // Keep the quick model switch for an unnamed single connection.
                  // Named configurations are selected exactly as they were saved.
                  for (final member
                      in speech.accounts.length == 1 &&
                              account.name.isEmpty &&
                              account.models.every((m) => m.name.isEmpty)
                          ? account.choices
                          : account.models)
                    Builder(
                      builder: (context) {
                        final target = account.target(member);
                        final current = target.matches(speech.connection);
                        final key = current
                            ? 'live-model-bailian'
                            : speech.accounts.length == 1 &&
                                  !account.models.contains(member)
                            ? 'live-model-${member.modelId}'
                            : 'live-model-${account.id}-${member.id}';
                        final mixed = member.modelId == bailianParaformerModel;
                        final selected = speech.enabled && current;
                        return ListTile(
                          key: Key(key),
                          titleAlignment: ListTileTitleAlignment.top,
                          title: BailianModelTitle(
                            modelId: member.modelId,
                            alias: member.name,
                            language: member.language,
                          ),
                          subtitle: Text(
                            bailianModelHint(member.modelId, l10n),
                            style: TextStyle(
                              color: context.productColors.onSurfaceVariant,
                            ),
                          ),
                          selected: selected,
                          trailing: selected
                              ? const Icon(Icons.check_rounded)
                              : mixed
                              ? const Icon(Icons.chevron_right_rounded)
                              : null,
                          enabled:
                              !saving && !_speechBusy && !speech.loadFailed,
                          onTap: () =>
                              choose(account: account, cloudModel: member),
                        );
                      },
                    ),
                ],
                ListTile(
                  key: const Key('default-add-speech'),
                  leading: const Icon(Icons.add),
                  enabled: !saving,
                  title: Text(l10n.settingsAddSpeechService),
                  onTap: () async {
                    await _openServices(AiServicePurpose.realtime);
                    if (sheet.mounted) update(() {});
                  },
                ),
                if (speech.enabled && speech.connection != null) ...[
                  const Divider(height: ProductMetrics.gutter),
                  SwitchListTile.adaptive(
                    key: const Key('live-auto-fallback'),
                    title: Text(l10n.speechAutoFallback),
                    subtitle: Text(_localDefaultLabel),
                    value: speech.autoFallback,
                    onChanged: saving || _speechBusy || speech.loadFailed
                        ? null
                        : (value) => savePreference(
                            () => speech.setAutoFallback(value),
                          ),
                  ),
                  if (speech.autoFallback && !needsRepair(_localId))
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: ProductMetrics.compactGap,
                      ),
                      child: Text(
                        l10n.speechAutoFallbackHint,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: context.productColors.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ],
              if (error != null) _PickerError(error!),
            ],
          );
        },
      ),
    );
  }

  Future<void> _pickPostLanguage(PostLanguagePreference preference) async {
    await preference.initialize();
    if (!mounted) return;
    final language = await showPreferencePicker(
      context,
      title: l10n.postDefault,
      keyPrefix: 'post-language',
      options: PostLanguage.values,
      selected: preference.value,
      label: (option) => option.label,
      hint: l10n.postLanguageHint,
    );
    if (language == null) return;
    try {
      await preference.write(language);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.operationFailedTryAgain)));
      }
    }
  }

  String get _liveDefaultLabel {
    final speech = _speech;
    if (speech == null) return _localDefaultLabel;
    if (speech.loadFailed) return l10n.speechStorageError;
    final target = speech.connection;
    if (!speech.enabled || target == null) return _localDefaultLabel;
    final name = bailianTargetLabel(target, l10n);
    final account = speech.selectedAccount;
    if (speech.accounts.length > 1 &&
        account != null &&
        account.name.isNotEmpty) {
      return '${speech.accountLabel(account)} · $name';
    }
    return l10n.liveCloudSelection(name);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsGroup(
          title: l10n.defaultUsesGroup,
          indent: SettingsGroup.labelInset,
          children: [
            SettingsNavigationRow(
              key: const Key('settings-default-live'),
              icon: Icons.graphic_eq,
              title: l10n.liveTranscription,
              value: _liveDefaultLabel,
              onTap: _speechBusy ? null : _pickLive,
            ),
            if (widget.postPreference case final preference?)
              SettingsNavigationRow(
                key: const Key('settings-post-language'),
                icon: Icons.transcribe_outlined,
                title: l10n.postDefault,
                value: preference.value.label,
                onTap: () => _pickPostLanguage(preference),
              ),
            for (final kind in [AiRunKind.summary, AiRunKind.chat])
              SettingsNavigationRow(
                key: Key(
                  kind == AiRunKind.summary
                      ? 'settings-default-summary'
                      : 'settings-default-chat',
                ),
                icon: kind == AiRunKind.summary
                    ? Icons.description_outlined
                    : Icons.auto_awesome_outlined,
                title: kind == AiRunKind.summary
                    ? l10n.aiSummary
                    : l10n.settingsAskAi,
                value: _defaultLabel(
                  kind == AiRunKind.summary ? _summary : _chat,
                ),
                onTap: kind == AiRunKind.summary
                    ? _openSummaryPreferences
                    : () => _pickText(kind),
              ),
          ],
        ),
        SettingsGroup.gap,
        SettingsGroup(
          title: l10n.modelsAndServicesGroup,
          indent: SettingsGroup.labelInset,
          children: [
            SettingsNavigationRow(
              key: const Key('product-model-version'),
              icon: Icons.memory,
              title: l10n.deviceSpeechModels,
              onTap: widget.openLocalModels,
            ),
            SettingsNavigationRow(
              key: const Key('product-ai-settings'),
              icon: Icons.tune,
              title: l10n.svcManagement,
              onTap: _openServices,
            ),
          ],
        ),
      ],
    );
  }
}

class _GroupHeading extends StatelessWidget {
  const _GroupHeading(this.title);
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(4, 8, 4, 4),
    child: SettingsSectionTitle(title: title),
  );
}

class _PickerError extends StatelessWidget {
  const _PickerError(this.message);
  final String message;
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );
}
