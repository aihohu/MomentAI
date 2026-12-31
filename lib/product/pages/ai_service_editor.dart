part of 'ai_settings_page.dart';

/// Connection creation, connection edits and model edits use one form. Model
/// edits keep connection credentials and sibling model profiles intact.
class AiServiceEditorPage extends StatelessWidget {
  const AiServiceEditorPage({
    super.key,
    required this.services,
    this.preset,
    this.existing,
    this.modelOnly = false,
    this.model,
    this.onDelete,
  });
  final AiServices services;
  final AiProviderPreset? preset;
  final AiServiceCredentials? existing;
  final bool modelOnly;
  final AiModelProfile? model;
  final Future<bool> Function()? onDelete;
  @override
  Widget build(BuildContext context) => _ServiceEditor(
    services: services,
    preset: preset ?? aiPreset(existing?.service.presetId ?? 'custom'),
    owner: existing,
    model: model,
    onDelete: onDelete,
    modelOnly: modelOnly,
  );
}

/// Compatibility editor for callers that only need a model profile as a result.
class AiModelEditorPage extends StatelessWidget {
  const AiModelEditorPage({super.key, required this.apiKind, this.existing});
  final AiApiKind apiKind;
  final AiModelProfile? existing;
  @override
  Widget build(BuildContext context) => _ServiceEditor(
    preset: aiPreset('custom'),
    model: existing,
    modelOnly: true,
    standaloneKind: apiKind,
  );
}

class _ServiceEditor extends StatefulWidget {
  const _ServiceEditor({
    required this.preset,
    required this.modelOnly,
    this.services,
    this.owner,
    this.model,
    this.onDelete,
    this.standaloneKind,
  });
  final AiServices? services;
  final AiServiceCredentials? owner;
  final AiModelProfile? model;
  final Future<bool> Function()? onDelete;
  final AiProviderPreset preset;
  final AiApiKind? standaloneKind;
  final bool modelOnly;
  @override
  State<_ServiceEditor> createState() => _EditorState();
}

class _EditorState extends State<_ServiceEditor> with WidgetsBindingObserver {
  final _key = TextEditingController();
  late final _ownerName = TextEditingController(
    text: widget.owner?.service.name ?? '',
  );
  late final _url = TextEditingController(
    text: widget.owner?.service.baseUrl ?? widget.preset.baseUrl,
  );
  late final _modelId = TextEditingController(
    text: widget.model?.modelId ?? '',
  );
  late final _alias = TextEditingController(
    text: widget.model?.name == widget.model?.modelId
        ? ''
        : widget.model?.name ?? '',
  );
  late AiApiKind _kind =
      widget.standaloneKind ??
      widget.owner?.service.apiKind ??
      widget.preset.apiKind;
  late final _limit = TextEditingController(
    text:
        widget.model?.outputTokenLimit?.toString() ??
        (_kind == AiApiKind.anthropic ? '8192' : ''),
  );
  late String _parameter = widget.model?.tokenLimitParameter ?? 'max_tokens';
  late bool _usage = widget.model?.includeUsage ?? false;
  late final _connectionId = widget.owner?.service.id ?? newAiId();
  late final _memberId = widget.model?.id ?? newAiId();
  late String? _testMember = widget.owner?.service.models.firstOrNull?.id;
  late final List<Object?> _initial = _snapshot();
  List<String> _discovered = [];
  final _reports = <String, AiCapabilityEvidence?>{};
  String get _base => _url.text.trim().replaceAll(RegExp(r'/+$'), '');
  String get _requestKey {
    final owner = widget.owner, service = owner?.service;
    final same =
        service != null &&
        service.presetId == widget.preset.id &&
        service.apiKind == _kind &&
        service.baseUrl == _base;
    return same && _key.text.trim().isEmpty ? owner!.apiKey : _key.text.trim();
  }

  AiCapabilityEvidence? _report(String id, AiModelProfile? model) {
    final report = _reports.containsKey(id) ? _reports[id] : model?.evidence;
    return report != null && report.matches(widget.preset.id, _kind, _base, id)
        ? report
        : null;
  }

  AiModelCapabilities? _capabilities(String id, AiModelProfile? model) =>
      _report(id, model)?.value ??
      AiModelCapabilities.official(widget.preset.id, _kind, _base, id);
  AiCapabilityEvidence _evidence(String id, AiModelCapabilities caps) =>
      AiCapabilityEvidence(widget.preset.id, _kind, _base, id, caps);
  bool get _canTest {
    final model = _hasModelFields
        ? widget.model
        : widget.owner?.service.models
              .where((m) => m.id == _testMember)
              .firstOrNull;
    final id = _hasModelFields ? _modelId.text.trim() : model?.modelId ?? '';
    return (_capabilities(id, model)?.task ?? AiModelTask.chat) ==
        AiModelTask.chat;
  }

  bool _working = false, _allowPop = false, _dialog = false;
  String? _error, _notice;
  AiCancellation? _cancel;

  bool get _hasModelFields => widget.modelOnly || widget.owner == null;
  bool get _standalone => widget.services == null;
  List<TextEditingController> get _fields => [
    _key,
    _ownerName,
    _url,
    _modelId,
    _alias,
    _limit,
  ];
  List<Object?> _snapshot() => [
    for (final field in _fields) field.text,
    _kind,
    _parameter,
    _usage,
    _report(_modelId.text.trim(), widget.model),
  ];
  bool get _dirty {
    final current = _snapshot();
    for (var i = 0; i < current.length; i++) {
      if (current[i] != _initial[i]) return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initial;
    for (final field in _fields) {
      field.addListener(_edited);
    }
    _url.addListener(_clearDiscovery);
    _key.addListener(_clearDiscovery);
  }

  void _clearDiscovery() {
    _discovered = [];
    _reports.clear();
  }

  void _edited() {
    if (mounted) {
      setState(() {
        _error = null;
        _notice = null;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _cancel?.cancel();
    }
  }

  @override
  void dispose() {
    _cancel?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _back() async {
    if (_dialog) return;
    if (_working) {
      _cancel?.cancel();
      return;
    }
    _dialog = true;
    final s = context.strings;
    final leave = await showDialog<bool>(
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
            key: const Key('ai-discard-edits'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.svcDiscard),
          ),
        ],
      ),
    );
    _dialog = false;
    if (leave != true || !mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  AiModelProfile _model() {
    final id = _modelId.text.trim(), limit = _limit.text.trim();
    if (id.isEmpty) throw AiFailure(l10n.enterAValidModelId);
    if (_kind == AiApiKind.anthropic && limit.isEmpty) {
      throw AiFailure(l10n.requiredForAnthropicMessagesEnterAPositive);
    }
    return AiModelProfile(
      id: _memberId,
      name: _alias.text.trim().isEmpty ? id : _alias.text,
      modelId: id,
      evidence: _report(id, widget.model),
      outputTokenLimit: limit.isEmpty ? null : int.tryParse(limit) ?? 0,
      tokenLimitParameter: _kind == AiApiKind.anthropic
          ? 'max_tokens'
          : _parameter,
      includeUsage: _kind == AiApiKind.openAiCompatible && _usage,
    );
  }

  AiServiceCredentials _draft() {
    final previous = widget.owner;
    final models = [...?previous?.service.models];
    if (_hasModelFields) {
      final model = _model();
      if (models.any((m) => m.id != model.id && m.modelId == model.modelId)) {
        throw AiFailure(l10n.svcDuplicateModel);
      }
      final index = models.indexWhere((m) => m.id == model.id);
      if (index < 0) {
        models.add(model);
      } else {
        models[index] = model;
      }
    }
    final base = _url.text.trim().replaceAll(RegExp(r'/+$'), '');
    final changedDestination =
        previous != null &&
        (previous.service.baseUrl != base || previous.service.apiKind != _kind);
    final profile = AiServiceProfile(
      id: _connectionId,
      name: _ownerName.text.trim().isEmpty
          ? _providerName(context, widget.preset)
          : _ownerName.text,
      presetId: widget.preset.id,
      baseUrl: base,
      apiKind: _kind,
      models: models,
      revision:
          (previous?.service.revision ?? 1) + (changedDestination ? 1 : 0),
    );
    for (final model in profile.models) {
      AiConfiguration.fromProfiles(profile, model);
    }
    return widget.services!.connectionCredential(
      profile,
      previous: previous,
      enteredKey: _key.text,
    );
  }

  Future<void> _submit({bool remove = false}) async {
    if (_working) return;
    setState(() {
      _working = true;
      _error = null;
      _notice = null;
    });
    try {
      if (remove) {
        if (await widget.onDelete!() && mounted) Navigator.pop(context, true);
        return;
      }
      if (_standalone) {
        Navigator.pop(context, _model());
        return;
      }
      final value = _draft();
      await widget.services!.saveConnection(value, previous: widget.owner);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _error = _failure(e, l10n.couldNotSaveTryAgain));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _request(bool discover, {bool readCapabilities = false}) async {
    if (_working) return;
    final services = widget.services!,
        preset = widget.preset,
        s = context.strings;
    final status = services.availability(preset.id, baseUrl: _url.text.trim());
    if (status != AiServiceAvailability.available) {
      final fromAddress = aiPreset(inferAiPreset(_url.text.trim()));
      await showAiAvailability(
        context,
        fromAddress.regionUrl != null ? fromAddress : preset,
        status,
      );
      return;
    }
    final cancel = AiCancellation();
    _cancel = cancel;
    setState(() {
      _working = true;
      _error = null;
      _notice = null;
    });
    try {
      if (readCapabilities) {
        final id = _modelId.text.trim();
        final caps = await services.describeNativeModel(
          presetId: preset.id,
          apiKind: _kind,
          baseUrl: _base,
          apiKey: _requestKey,
          model: id,
          cancellation: cancel,
        );
        cancel.check();
        if (!mounted) return;
        _reports[id] = caps == null ? null : _evidence(id, caps);
        if (caps == null) _notice = s.capUnknownHint;
      } else if (discover) {
        final reports = <String, AiCapabilityEvidence>{};
        final values = await services.discoverModels(
          presetId: preset.id,
          apiKind: _kind,
          baseUrl: _url.text.trim(),
          apiKey: _requestKey,
          includeAll: true,
          onCapability: (id, caps) => reports[id] = _evidence(id, caps),
          cancellation: cancel,
        );
        cancel.check();
        if (!mounted) return;
        setState(() {
          _discovered = values;
          _reports.addAll(reports);
        });
        if (values.isEmpty) {
          _notice = s.svcNoFetchedModels;
        } else {
          await _pickModelId();
        }
      } else {
        final connection = _draft(), models = connection.service.models;
        final model = _hasModelFields
            ? models.firstWhere((m) => m.id == _memberId)
            : models.firstWhere((m) => m.id == _testMember);
        if (!connection.service.allowsText(model)) {
          throw AiFailure(s.capUnavailableText);
        }
        final config = AiConfiguration.fromProfiles(connection.service, model);
        final yes = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text(s.svcTestText),
            content: Text(
              '${model.name}\n${config.endpoint}\n\n${s.svcTestMessage}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(s.cancel),
              ),
              FilledButton(
                key: const Key('ai-confirm-test'),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(s.svcTestText),
              ),
            ],
          ),
        );
        if (yes != true || !mounted) return;
        cancel.check();
        var finished = false;
        var hasText = false;
        await for (final event in services.provider.generate(
          AiCredentials(config, connection.apiKey),
          [AiMessage('user', s.replyOnlyWithOk)],
          cancel,
        )) {
          hasText = hasText || event.text.trim().isNotEmpty;
          finished = finished || event.finished;
        }
        cancel.check();
        if (!finished || !hasText) {
          throw AiFailure(s.theTestResponseDidNotFinish);
        }
        _notice = s.connectionTestPassedOnlyAFixedTest;
      }
    } catch (e) {
      if (mounted) {
        _error = _failure(
          e,
          readCapabilities
              ? s.aiDiscoveryUnavailable
              : discover
              ? s.svcManualModelAfterFailure
              : s.connectionTestFailedCheckYourSettings,
        );
      }
    } finally {
      _cancel = null;
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _pickModelId() async {
    final values = {..._discovered, ...widget.preset.modelIds}.toList();
    if (values.isEmpty) return;
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SettingsSheetBody(
        title: ctx.strings.svcSuggestions,
        children: [
          for (final id in values)
            ListTile(
              title: Text(id),
              selected: _modelId.text.trim() == id,
              trailing: _modelId.text.trim() == id
                  ? const Icon(Icons.check_rounded)
                  : null,
              subtitle: Text(
                capabilityLabel(_capabilities(id, null), ctx.strings),
              ),
              onTap: () => Navigator.pop(ctx, id),
            ),
        ],
      ),
    );
    if (id != null && mounted) _modelId.text = id;
  }

  Widget _input(
    TextEditingController field,
    String label,
    String id, {
    String? helper,
    TextInputType? type,
    bool secret = false,
    Widget? suffix,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextField(
      key: Key(id),
      controller: field,
      enabled: !_working,
      keyboardType: type,
      autocorrect: false,
      enableSuggestions: false,
      obscureText: secret,
      enableIMEPersonalizedLearning: !secret,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        suffixIcon: suffix,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = context.strings,
        preset = widget.preset,
        readOnly = widget.modelOnly;
    final title = _standalone || widget.modelOnly
        ? (widget.model == null ? s.addModel : s.editModel)
        : widget.owner == null
        ? s.svcAddConnection
        : s.svcEditConnection;

    return PopScope(
      canPop: _allowPop || !_dirty && !_working,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_back());
      },
      child: Scaffold(
        appBar: settingsAppBar(
          context,
          title,
          actions: [
            if (widget.onDelete != null)
              PopupMenuButton<String>(
                key: const Key('ai-model-actions'),
                enabled: !_working,
                onSelected: (_) => _submit(remove: true),
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'remove', child: Text(s.deleteModel)),
                ],
              ),
          ],
        ),
        body: SettingsFormBody(
          child: ListView(
            key: Key(
              widget.modelOnly
                  ? 'ai-model-editor-scroll'
                  : 'ai-service-editor-scroll',
            ),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              if (!_standalone) ...[
                Text(
                  _providerName(context, preset),
                  style: context.productSectionTitle,
                ),
                const SizedBox(height: ProductMetrics.gutter),
                if (readOnly) ...[
                  SettingsGroup(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(ProductMetrics.gutter),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.owner!.service.name,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: ProductMetrics.compactGap),
                            SelectableText(
                              widget.owner!.service.baseUrl,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color:
                                        context.productColors.onSurfaceVariant,
                                  ),
                            ),
                            const SizedBox(height: ProductMetrics.compactGap),
                            Text(
                              '${widget.owner!.service.apiKind.label} · ${widget.owner!.apiKey.isEmpty ? s.svcNoCredential : s.svcSavedCredential}',
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color:
                                        context.productColors.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  if (preset.custom)
                    DropdownButtonFormField<AiApiKind>(
                      key: const Key('ai-api-kind'),
                      initialValue: _kind,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: s.apiProtocol),
                      items: [
                        for (final kind in AiApiKind.values)
                          DropdownMenuItem(
                            value: kind,
                            child: Text(kind.label),
                          ),
                      ],
                      onChanged: _working
                          ? null
                          : (v) {
                              if (v != null) {
                                setState(() {
                                  _kind = v;
                                  _clearDiscovery();
                                  if (v == AiApiKind.anthropic &&
                                      _limit.text.isEmpty) {
                                    _limit.text = '8192';
                                  }
                                });
                              }
                            },
                    ),
                  if (preset.custom) const SizedBox(height: 16),
                  _input(
                    _key,
                    preset.keyOptional ? s.svcOptionalKey : 'API Key',
                    'ai-api-key',
                    secret: true,
                    helper:
                        widget.owner != null && widget.owner!.apiKey.isNotEmpty
                        ? s.alreadySavedLeaveBlankToKeepIt
                        : s.savedOnlyInDeviceSecureStorage,
                  ),
                  if (widget.owner == null &&
                      preset.baseUrl.isNotEmpty &&
                      !preset.custom)
                    ExpansionTile(
                      key: const Key('ai-connection-options'),
                      shape: const Border(),
                      collapsedShape: const Border(),
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Base URL'),
                      subtitle: ValueListenableBuilder(
                        valueListenable: _url,
                        builder: (_, value, _) {
                          final target = Uri.tryParse(value.text.trim());
                          if (target == null ||
                              target.host.isEmpty ||
                              target.userInfo.isNotEmpty) {
                            return const SizedBox.shrink();
                          }
                          return Text(target.authority);
                        },
                      ),
                      childrenPadding: const EdgeInsets.only(
                        top: ProductMetrics.inlineGap,
                      ),
                      children: [
                        _input(
                          _url,
                          s.svcServerAddress,
                          'ai-base-url',
                          helper: preset.local ? s.svcLocalAddress : null,
                          type: TextInputType.url,
                        ),
                        _input(
                          _ownerName,
                          s.svcConnectionAlias,
                          'ai-service-name',
                        ),
                      ],
                    )
                  else ...[
                    _input(
                      _url,
                      s.svcServerAddress,
                      'ai-base-url',
                      helper: preset.local ? s.svcLocalAddress : null,
                      type: TextInputType.url,
                    ),
                    _input(_ownerName, s.svcConnectionAlias, 'ai-service-name'),
                  ],
                ],
              ],
              if (_hasModelFields) ...[
                if (!_standalone) ...[
                  const SizedBox(height: ProductMetrics.gutter),
                  SettingsSectionTitle(title: s.svcModelGroup),
                  const SizedBox(height: ProductMetrics.itemGap),
                ],
                _input(
                  _modelId,
                  s.modelId,
                  'ai-model',
                  helper: s.svcModelIdHint,
                  suffix:
                      widget.preset.modelIds.isNotEmpty ||
                          _discovered.isNotEmpty
                      ? IconButton(
                          tooltip: s.svcSuggestions,
                          onPressed: _working ? null : _pickModelId,
                          icon: const Icon(Icons.expand_more),
                        )
                      : null,
                ),
                _input(_alias, s.svcAlias, 'ai-model-name'),
                if (!_standalone && preset.supportsDiscovery)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const Key('ai-discover-models'),
                      onPressed: _working ? null : () => _request(true),
                      icon: const Icon(Icons.refresh),
                      label: Text(s.svcFetchModels),
                    ),
                  ),
                if (!_standalone && _modelId.text.trim().isNotEmpty) ...[
                  ModelCapabilityPanel(
                    _capabilities(_modelId.text.trim(), widget.model),
                  ),
                  if (preset.local)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const Key('ai-read-capabilities'),
                        onPressed: _working
                            ? null
                            : () => _request(false, readCapabilities: true),
                        icon: const Icon(Icons.info_outline),
                        label: Text(s.capRead),
                      ),
                    ),
                ],
                ExpansionTile(
                  key: const Key('ai-model-advanced'),
                  shape: const Border(),
                  collapsedShape: const Border(),
                  tilePadding: EdgeInsets.zero,
                  title: Text(s.compatibility),
                  childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: SettingsSectionTitle(title: s.responseTokenBudget),
                    ),
                    const SizedBox(height: ProductMetrics.itemGap),
                    _input(
                      _limit,
                      s.useServiceDefault,
                      'ai-output-limit',
                      type: TextInputType.number,
                      helper: _kind == AiApiKind.anthropic
                          ? s.requiredForAnthropicMessagesEnterAPositive
                          : s.optionalLeaveBlankToOmitTheOutput,
                    ),
                    if (_kind == AiApiKind.openAiCompatible) ...[
                      DropdownButtonFormField<String>(
                        initialValue: _parameter,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: s.parameterForCustomBudget,
                        ),
                        items: [
                          for (final value in [
                            'max_tokens',
                            'max_completion_tokens',
                          ])
                            DropdownMenuItem(value: value, child: Text(value)),
                        ],
                        onChanged: _working
                            ? null
                            : (v) => setState(() => _parameter = v!),
                      ),
                      _ResponsiveSwitchSetting(
                        controlKey: const Key('ai-include-usage'),
                        title: s.showTokenUsage,
                        subtitle:
                            s.requestsStreamOptionsIncludeUsageWhenEnabled,
                        value: _usage,
                        onChanged: (v) {
                          if (!_working) setState(() => _usage = v);
                        },
                      ),
                    ] else
                      Text(s.anthropicMessagesUsesMaxTokensAndReads),
                  ],
                ),
              ] else if (widget.owner!.service.models.length > 1)
                DropdownButtonFormField<String>(
                  initialValue: _testMember,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: s.svcModelTestWhich),
                  items: [
                    for (final m in widget.owner!.service.models)
                      DropdownMenuItem(
                        value: m.id,
                        child: Text(m.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: _working
                      ? null
                      : (id) => setState(() => _testMember = id),
                ),
              if (!_standalone)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const Key('ai-test-connection'),
                    onPressed: _working || !_canTest
                        ? null
                        : () => _request(false),
                    icon: const Icon(Icons.network_check),
                    label: Text(s.svcTestText),
                  ),
                ),
              if (_cancel != null)
                TextButton(onPressed: _cancel!.cancel, child: Text(s.stopTest)),
            ],
          ),
        ),
        bottomNavigationBar: SettingsFormFooter(
          message: _error == null && _notice == null
              ? null
              : Semantics(
                  liveRegion: true,
                  child: Text(
                    _error ?? _notice!,
                    key: const Key('ai-settings-notice'),
                    style: TextStyle(
                      color: _error != null
                          ? Theme.of(context).colorScheme.error
                          : context.productColors.primary,
                    ),
                  ),
                ),
          action: FilledButton(
            key: Key(widget.modelOnly ? 'ai-save-model' : 'ai-save-settings'),
            onPressed: _working ? null : _submit,
            child: Text(
              widget.modelOnly ? s.saveModel : s.saveConnectionLabel,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}

class _ResponsiveSwitchSetting extends StatelessWidget {
  const _ResponsiveSwitchSetting({
    required this.controlKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final Key controlKey;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scaler = MediaQuery.textScalerOf(context);
      final stacked = constraints.maxWidth < 300 || scaler.scale(14) > 19;
      final copy = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(
              color: context.productColors.onSurfaceVariant,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      );
      final control = Switch.adaptive(
        key: controlKey,
        value: value,
        onChanged: onChanged,
      );
      if (stacked) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            copy,
            Align(alignment: Alignment.centerRight, child: control),
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: copy),
          const SizedBox(width: 12),
          control,
        ],
      );
    },
  );
}
