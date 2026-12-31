part of 'ai_settings_page.dart';

class _Directory extends StatefulWidget {
  const _Directory({
    required this.services,
    required this.speech,
    required this.initialPurpose,
  });
  final AiServices services;
  final BailianSettings? speech;
  final AiServicePurpose initialPurpose;
  @override
  State<_Directory> createState() => _DirectoryState();
}

class _DirectoryState extends State<_Directory> {
  late AiServicePurpose _purpose = widget.initialPurpose;
  final _search = TextEditingController();
  bool _opening = false;
  String? _error;
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static const _searchAliases = <String, List<String>>{
    'openai': ['ChatGPT'],
    'anthropic': ['克劳德'],
    'gemini': ['谷歌'],
    'dashscope': ['通义千问', 'Qwen'],
    'deepseek': ['深度求索'],
  };

  Future<void> _choose(AiProviderPreset p) async {
    if (_opening) return;
    final status = widget.services.availability(p.id);
    if (status != AiServiceAvailability.available) {
      await showAiAvailability(context, p, status);
      return;
    }
    setState(() {
      _opening = true;
      _error = null;
    });
    try {
      final catalog = await widget.services.readModels();
      await widget.speech?.initialize();
      if (!mounted) return;
      final allowText = _purpose != AiServicePurpose.realtime;
      final allowSpeech =
          p.supportsSpeech &&
          widget.speech != null &&
          _purpose != AiServicePurpose.text;
      final connected =
          catalog.services.any((e) => e.presetId == p.id) && allowText ||
          allowSpeech && widget.speech?.connection != null;
      bool? saved;
      if (connected) {
        saved = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => _VendorPage(
              services: widget.services,
              speech: widget.speech,
              preset: p,
              purpose: _purpose,
              returnOnSave: true,
            ),
          ),
        );
      } else {
        saved = await _newConnection(
          context,
          widget.services,
          widget.speech,
          p,
          allowText: allowText,
          allowSpeech: allowSpeech,
        );
      }
      if (saved == true && mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(
          () =>
              _error = _failure(e, l10n.couldNotReadSecureStorageUnlockYour265),
        );
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, query = _search.text.trim().toLowerCase();
    final options = aiProviderPresets.where((p) {
      if (_purpose == AiServicePurpose.realtime && !p.supportsSpeech) {
        return false;
      }
      if (query.isEmpty) return true;
      return [
        p.id,
        ...?_searchAliases[p.id],
        p.nameEn,
        p.nameZh,
      ].any((v) => v.toLowerCase().contains(query));
    }).toList();
    return Scaffold(
      appBar: settingsAppBar(context, s.svcAddProvider),
      body: SettingsBody(
        child: ListView(
          key: const Key('ai-directory-scroll'),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: TextField(
                key: const Key('ai-directory-search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: ProductMetrics.itemGap,
                    vertical: 10,
                  ),
                  prefixIcon: const Icon(
                    Icons.search,
                    size: ProductMetrics.iconMedium,
                  ),
                  hintText: s.svcSearchProviders,
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: s.clearSearch,
                          onPressed: () => setState(_search.clear),
                          icon: const Icon(Icons.close),
                        ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final purpose in AiServicePurpose.values)
                    ChoiceChip(
                      showCheckmark: false,
                      shape: const StadiumBorder(),
                      side: BorderSide.none,
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      backgroundColor:
                          context.productColors.surfaceContainerLow,
                      selectedColor: context.productColors.primaryContainer,
                      labelStyle: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(
                            color: _purpose == purpose
                                ? context.productColors.onPrimaryContainer
                                : context.productColors.onSurfaceVariant,
                            fontWeight: _purpose == purpose
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                      key: Key('ai-purpose-${purpose.name}'),
                      label: Text(_purposeLabel(purpose, s)),
                      selected: _purpose == purpose,
                      onSelected: _opening
                          ? null
                          : (_) => setState(() => _purpose = purpose),
                    ),
                ],
              ),
            ),
            if (_purpose == AiServicePurpose.realtime)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ProductMetrics.gutter,
                  vertical: ProductMetrics.compactGap,
                ),
                child: Text(
                  s.svcFileLocal,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: context.productColors.onSurfaceVariant,
                  ),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (options.isEmpty)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    Text(s.svcNoResults),
                    if (_purpose == AiServicePurpose.all ||
                        _purpose == AiServicePurpose.text)
                      TextButton(
                        onPressed: () => _choose(aiPreset('custom')),
                        child: Text(s.svcAddCustom),
                      ),
                    if (query.isNotEmpty)
                      TextButton(
                        onPressed: () => setState(_search.clear),
                        child: Text(s.clearSearch),
                      ),
                  ],
                ),
              ),
            for (final p in options) ...[
              if (p != options.first)
                const Divider(
                  height: 1,
                  indent: ProductMetrics.gutter,
                  endIndent: ProductMetrics.gutter,
                ),
              ListTile(
                key: Key('ai-preset-${p.id}'),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: ProductMetrics.gutter,
                ),
                minTileHeight: ProductMetrics.touchTarget,
                title: Text(_providerName(context, p)),
                subtitle: switch (_availabilityLabel(
                  widget.services.availability(p.id),
                  s,
                )) {
                  final label? => Text(label),
                  null => null,
                },
                trailing: const Icon(
                  Icons.chevron_right_rounded,
                  size: ProductMetrics.icon,
                ),
                onTap: _opening ? null : () => _choose(p),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Future<bool?> _newConnection(
  BuildContext context,
  AiServices services,
  BailianSettings? settings,
  AiProviderPreset preset, {
  required bool allowText,
  required bool allowSpeech,
}) async {
  if (!allowText && !allowSpeech) return false;
  final s = context.strings;
  var speech = allowSpeech && !allowText;
  if (allowText && allowSpeech) {
    final selected = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SettingsSheetBody(
        title: s.svcPickType,
        children: [
          ListTile(
            key: const Key('ai-create-text'),
            leading: const Icon(Icons.subject),
            title: Text(s.connectionForText),
            onTap: () => Navigator.pop(ctx, false),
          ),
          ListTile(
            key: const Key('ai-create-speech'),
            leading: const Icon(Icons.graphic_eq),
            title: Text(s.connectionForSpeech),
            onTap: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return false;
    speech = selected;
  }
  if (speech) {
    return Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => BailianSettingsPage(
          settings: settings!,
          connectionOnly: true,
          newAccount: true,
        ),
      ),
    );
  }
  return Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) => AiServiceEditorPage(services: services, preset: preset),
    ),
  );
}

class _VendorPage extends StatefulWidget {
  const _VendorPage({
    required this.services,
    required this.speech,
    required this.preset,
    this.purpose = AiServicePurpose.all,
    this.returnOnSave = false,
  });
  final AiServices services;
  final BailianSettings? speech;
  final AiProviderPreset preset;
  final AiServicePurpose purpose;
  final bool returnOnSave;
  @override
  State<_VendorPage> createState() => _VendorState();
}

enum _ModelFamily {
  all,
  language,
  vision,
  multimodal,
  speech,
  embedding,
  unknown;

  String label(AppLocalizations s) => switch (this) {
    all => s.svcAll,
    language => s.capLanguageModel,
    vision => s.capVisualModel,
    multimodal => s.capMultimodalModel,
    speech => s.capSpeechModel,
    embedding => s.capEmbedding,
    unknown => s.capUnknown,
  };

  bool includes(AiModelCapabilities? caps) {
    if (this == all) return true;
    if (caps == null) return this == unknown;
    final modes = {...caps.inputs, ...caps.outputs};
    return switch (this) {
      language => caps.task == AiModelTask.chat,
      vision =>
        modes.contains(AiModality.image) || modes.contains(AiModality.video),
      multimodal => caps.inputs.length > 1 || caps.outputs.length > 1,
      speech => modes.contains(AiModality.audio),
      embedding => caps.task == AiModelTask.embedding,
      _ => false,
    };
  }
}

class _VendorState extends State<_VendorPage> {
  AiModelCatalog? _catalog;
  int? _catalogRevision;
  String? _selected, _error;
  _ModelFamily _family = _ModelFamily.all;
  bool _busy = false;
  bool get _allowText => widget.purpose != AiServicePurpose.realtime;
  bool get _allowSpeech =>
      widget.preset.supportsSpeech &&
      widget.speech != null &&
      widget.purpose != AiServicePurpose.text;
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await widget.speech?.initialize();
      final revision = widget.services.revision;
      final value = await widget.services.readModels();
      if (mounted) {
        setState(() {
          _catalog = value;
          _catalogRevision = revision;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(
          () =>
              _error = _failure(e, l10n.couldNotReadSecureStorageUnlockYour265),
        );
      }
    }
  }

  Future<void> _finish(bool? changed) async {
    if (!mounted || changed != true) return;
    if (widget.returnOnSave) {
      Navigator.pop(context, true);
      return;
    }
    await _load();
  }

  Future<void> _add() async {
    final available = widget.services.availability(widget.preset.id);
    if (available != AiServiceAvailability.available) {
      await showAiAvailability(context, widget.preset, available);
      return;
    }
    final priorIds = _catalog?.services.map((e) => e.id).toSet() ?? {};
    final priorSpeech = widget.speech?.accounts.map((a) => a.id).toSet() ?? {};
    final saved = await _newConnection(
      context,
      widget.services,
      widget.speech,
      widget.preset,
      allowText: _allowText,
      allowSpeech: _allowSpeech,
    );
    await _finish(saved);
    if (!mounted || saved != true || widget.returnOnSave) return;
    final added = _catalog?.services
        .where(
          (e) => e.presetId == widget.preset.id && !priorIds.contains(e.id),
        )
        .firstOrNull;
    if (added != null) {
      setState(() => _selected = 'text/${added.id}');
    } else {
      final addedSpeech = widget.speech?.accounts
          .where((a) => !priorSpeech.contains(a.id))
          .firstOrNull;
      if (addedSpeech != null) {
        setState(() => _selected = 'speech/${addedSpeech.id}');
      }
    }
  }

  Future<void> _edit(
    AiServiceProfile profile, {
    AiModelProfile? model,
    bool modelOnly = false,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    final AiServiceCredentials owner;
    try {
      owner = await widget.services.readForEditing(profile);
    } catch (e) {
      if (mounted) {
        setState(
          () =>
              _error = _failure(e, l10n.couldNotReadSecureStorageUnlockYour265),
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AiServiceEditorPage(
          services: widget.services,
          preset: widget.preset,
          existing: owner,
          modelOnly: modelOnly,
          model: model,
          onDelete: model == null ? null : () => _remove(profile, model, owner),
        ),
      ),
    );
    await _finish(saved);
  }

  Future<bool> _remove(
    AiServiceProfile owner, [
    AiModelProfile? model,
    AiServiceCredentials? previous,
  ]) async {
    if (_busy) return false;
    final s = context.strings, catalog = _catalog!;
    final revision = _catalogRevision;
    final entire = model == null || owner.models.length == 1;
    final defaults = [
      if (catalog.defaultSummaryServiceId == owner.id &&
          (entire || catalog.defaultSummaryModelId == model.id))
        s.aiSummary,
      if (catalog.defaultChatServiceId == owner.id &&
          (entire || catalog.defaultChatModelId == model.id))
        s.aiChat,
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(s.delete(model?.name ?? owner.name)),
        content: Text(
          [
            model == null
                ? s.svcRemoveConnectionBody
                : entire
                ? s.svcRemoveLastModel
                : s.svcRemoveModelBody,
            if (defaults.isNotEmpty)
              '${s.svcRemoveImpact}\n${defaults.join(' · ')}',
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.cancel),
          ),
          DialogDestructiveAction(
            key: const Key('ai-confirm-delete-service'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.delete353),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;
    setState(() => _busy = true);
    try {
      if (entire) {
        await widget.services.removeConnection(
          owner.id,
          expected: owner,
          expectedRevision: previous == null ? revision : null,
          previous: previous,
        );
      } else {
        final entry = owner;
        final profile = AiServiceProfile(
          id: entry.id,
          name: entry.name,
          apiKind: entry.apiKind,
          baseUrl: entry.baseUrl,
          presetId: entry.presetId,
          revision: entry.revision,
          models: entry.models.where((m) => m.id != model.id),
        );
        await widget.services.saveConnection(
          widget.services.connectionCredential(profile, previous: previous),
          previous: previous,
        );
      }
      if (mounted) await _load();
      return true;
    } catch (e) {
      if (previous != null) rethrow; // The editor is still the visible route.
      if (mounted) setState(() => _error = _failure(e, s.couldNotSaveTryAgain));
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _removeSpeech(
    BailianAccount account, [
    BailianSpeechModel? model,
  ]) async {
    final speech = widget.speech!, s = context.strings;
    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(model == null ? s.svcDeleteSpeech : s.deleteModel),
        content: Text(
          [
            if (model == null)
              speech.accountLabel(account)
            else
              bailianModelLabel(model.modelId, s, alias: model.name),
            if (model == null)
              s.svcRemoveConnectionBody
            else if (account.models.length == 1)
              s.svcRemoveLastModel
            else
              s.svcRemoveModelBody,
            if (speech.enabled &&
                speech.selectedAccount == account &&
                (model == null || speech.connection?.profileId == model.id))
              s.bailianDeleteDefault,
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.cancel),
          ),
          DialogDestructiveAction(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.delete353),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return false;
    setState(() => _busy = true);
    try {
      await speech.remove(account, model: model);
      await _load();
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is BailianConfirmationChanged
                  ? s.aiConnectionChanged
                  : s.speechStorageError,
            ),
          ),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _speechEditor(
    BailianAccount account, {
    bool modelOnly = false,
    BailianSpeechModel? model,
  }) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => BailianSettingsPage(
          settings: widget.speech!,
          connectionOnly: true,
          account: account,
          modelOnly: modelOnly,
          model: model,
          onDelete: model == null ? null : () => _removeSpeech(account, model),
        ),
      ),
    );
    await _finish(saved);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final entries =
        _catalog?.services
            .where((e) => _allowText && e.presetId == widget.preset.id)
            .toList() ??
        [];
    bool usesAddress(AiServiceProfile service) {
      final target = Uri.tryParse(service.baseUrl);
      return service.name == target?.host ||
          service.name == target?.authority ||
          service.name == service.baseUrl;
    }

    final labels = <String, String>{};
    for (final item in entries) {
      final peers = entries.where((other) => other.name == item.name).toList();
      final host = Uri.tryParse(item.baseUrl)?.authority ?? item.baseUrl;
      final sameHost = peers
          .where((other) => Uri.tryParse(other.baseUrl)?.authority == host)
          .toList();
      labels[item.id] = [
        s.svcModelGroup,
        item.name,
        if (peers.length > 1) host,
        if (sameHost.length > 1) '${sameHost.indexOf(item) + 1}',
      ].join(' · ');
    }
    final accounts = _allowSpeech
        ? widget.speech?.accounts ?? const <BailianAccount>[]
        : const <BailianAccount>[];
    final ids = [
      for (final entry in entries) 'text/${entry.id}',
      for (final a in accounts) 'speech/${a.id}',
    ];
    final current = ids.contains(_selected) ? _selected : ids.firstOrNull;
    final speech = accounts
        .where((a) => 'speech/${a.id}' == current)
        .firstOrNull;
    final entry = entries.where((e) => 'text/${e.id}' == current).firstOrNull;
    final members = entry == null
        ? const <AiModelProfile>[]
        : (widget.purpose == AiServicePurpose.text
                  ? entry.textModels
                  : entry.models)
              .toList();
    final groups = _ModelFamily.values
        .where(
          (family) => members.any(
            (model) => family.includes(entry!.capabilitiesFor(model)),
          ),
        )
        .toList();
    final filter =
        members.length > 1 && groups.length > 2 && groups.contains(_family)
        ? _family
        : _ModelFamily.all;
    final title = _providerName(context, widget.preset);
    final addConnection = ListTile(
      key: const Key('ai-add-connection'),
      textColor: context.productColors.primary,
      iconColor: context.productColors.primary,
      minLeadingWidth: ProductMetrics.icon,
      horizontalTitleGap: ProductMetrics.inlineGap,
      leading: const Icon(Icons.add_link_rounded, size: ProductMetrics.icon),
      title: Text(s.svcAddConnection),
      onTap: _busy ? null : _add,
    );
    return Scaffold(
      appBar: settingsAppBar(context, title),
      body: SettingsBody(
        child: _catalog == null && _error == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(ProductMetrics.gutter),
                children: [
                  if (_error != null)
                    ListTile(
                      title: Text(_error!),
                      trailing: TextButton(
                        onPressed: _load,
                        child: Text(s.retry),
                      ),
                    ),
                  if (entry == null && speech == null) addConnection,
                  if (ids.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(
                        bottom: ProductMetrics.groupGap,
                      ),
                      child: DropdownButtonFormField<String>(
                        key: ValueKey('ai-current-connection-$current'),
                        isExpanded: true,
                        initialValue: current,
                        decoration: InputDecoration(
                          labelText: s.svcPickConnection,
                        ),
                        items: [
                          for (final item in entries)
                            DropdownMenuItem(
                              value: 'text/${item.id}',
                              child: Text(
                                labels[item.id]!,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          for (final account in accounts)
                            DropdownMenuItem(
                              value: 'speech/${account.id}',
                              child: Text(
                                [
                                  s.svcSpeechConnection,
                                  widget.speech!.accountLabel(account),
                                ].join(' · '),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: _busy
                            ? null
                            : (id) => setState(() {
                                _selected = id;
                                _family = _ModelFamily.all;
                              }),
                      ),
                    ),
                  if (entry != null) ...[
                    SettingsGroup(
                      title: s.capConnection,
                      children: [
                        ListTile(
                          key: const Key('ai-edit-connection'),
                          title: Text(
                            usesAddress(entry) ? entry.baseUrl : entry.name,
                          ),
                          subtitle: Text(
                            usesAddress(entry)
                                ? entry.apiKind.label
                                : entry.baseUrl,
                          ),
                          trailing: const Icon(Icons.edit_outlined, size: 20),
                          onTap: () => _edit(entry),
                        ),
                        addConnection,
                      ],
                    ),
                    const SizedBox(height: ProductMetrics.groupGap),
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: ProductMetrics.itemGap,
                        bottom: ProductMetrics.inlineGap,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: SettingsSectionTitle(
                              title: filter == _ModelFamily.all
                                  ? s.svcModelGroup
                                  : filter.label(s),
                            ),
                          ),
                          if (members.length > 1 && groups.length > 2)
                            PopupMenuButton<_ModelFamily>(
                              key: const Key('model-family-filter'),
                              tooltip: s.capFilter,
                              icon: const Icon(Icons.filter_list),
                              initialValue: filter,
                              onSelected: (value) =>
                                  setState(() => _family = value),
                              itemBuilder: (_) => [
                                for (final group in groups)
                                  PopupMenuItem(
                                    value: group,
                                    child: Text(group.label(s)),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                    SettingsGroup(
                      children: [
                        for (final model in members.where(
                          (m) => filter.includes(entry.capabilitiesFor(m)),
                        ))
                          ListTile(
                            key: Key('ai-model-${model.id}'),
                            title: Text(model.name),
                            subtitle: Text(
                              [
                                if (model.name != model.modelId) model.modelId,
                                capabilityLabel(
                                  entry.capabilitiesFor(model),
                                  s,
                                ),
                              ].join(' · '),
                            ),
                            onTap: () =>
                                _edit(entry, model: model, modelOnly: true),
                            trailing: const Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                            ),
                          ),
                        ListTile(
                          key: const Key('ai-add-model'),
                          textColor: context.productColors.primary,
                          iconColor: context.productColors.primary,
                          minLeadingWidth: 20,
                          horizontalTitleGap: 8,
                          leading: const Icon(Icons.add, size: 20),
                          title: Text(s.addModel),
                          onTap: () => _edit(entry, modelOnly: true),
                        ),
                      ],
                    ),
                    const SizedBox(height: ProductMetrics.itemGap),
                    ListTile(
                      key: const Key('ai-delete-connection'),
                      textColor: context.productColors.error,
                      iconColor: context.productColors.error,
                      minLeadingWidth: 20,
                      horizontalTitleGap: 8,
                      leading: const Icon(Icons.delete_outline, size: 20),
                      title: Text(s.svcRemoveConnection),
                      onTap: _busy ? null : () => _remove(entry),
                    ),
                  ] else if (speech != null) ...[
                    SettingsGroup(
                      title: s.svcSpeechConnection,
                      children: [
                        ListTile(
                          key: const Key('ai-edit-connection'),
                          title: Text(speech.displayName),
                          subtitle: Text(
                            bailianAddressLabel(
                              BailianEndpointInfo.parse(
                                speech.endpoint.toString(),
                              )!,
                              s,
                            ),
                          ),
                          trailing: const Icon(Icons.edit_outlined, size: 20),
                          onTap: () => _speechEditor(speech),
                        ),
                        addConnection,
                      ],
                    ),
                    const SizedBox(height: ProductMetrics.groupGap),
                    SettingsGroup(
                      title: s.svcModelGroup,
                      children: [
                        for (final model in speech.models)
                          ListTile(
                            key: ValueKey('speech-member-${model.id}'),
                            title: Text(
                              bailianModelLabel(
                                model.modelId,
                                s,
                                alias: model.name,
                              ),
                            ),
                            subtitle: Text(model.modelId),
                            onTap: () => _speechEditor(
                              speech,
                              modelOnly: true,
                              model: model,
                            ),
                            trailing: const Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                            ),
                          ),
                        ListTile(
                          key: const Key('add-speech-model'),
                          textColor: context.productColors.primary,
                          iconColor: context.productColors.primary,
                          minLeadingWidth: 20,
                          horizontalTitleGap: 8,
                          leading: const Icon(Icons.add, size: 20),
                          title: Text(s.addModel),
                          onTap: () => _speechEditor(speech, modelOnly: true),
                        ),
                      ],
                    ),
                    const SizedBox(height: ProductMetrics.itemGap),
                    ListTile(
                      textColor: context.productColors.error,
                      iconColor: context.productColors.error,
                      minLeadingWidth: 20,
                      horizontalTitleGap: 8,
                      leading: const Icon(Icons.delete_outline, size: 20),
                      title: Text(s.svcDeleteSpeech),
                      onTap: _busy ? null : () => _removeSpeech(speech),
                    ),
                  ] else if (_error == null)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(s.svcNoConfiguredModels),
                    ),
                ],
              ),
      ),
    );
  }
}
