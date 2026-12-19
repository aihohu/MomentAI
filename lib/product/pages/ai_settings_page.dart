import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_presets.dart';
import '../../core/ai/ai_provider.dart';
import '../../core/ai/ai_request.dart';
import '../../core/asr/bailian_settings.dart';
import '../../l10n/app_localization.dart';
import '../ai_services.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/dialog_destructive_action.dart';
import '../widgets/model_capability_panel.dart';
import '../widgets/settings_navigation_row.dart';
import 'bailian_settings_page.dart';

part 'ai_service_directory.dart';
part 'ai_service_editor.dart';

enum AiServicePurpose { all, text, realtime }

String _purposeLabel(AiServicePurpose purpose, AppLocalizations s) =>
    switch (purpose) {
      AiServicePurpose.all => s.svcAll,
      AiServicePurpose.text => s.svcText,
      AiServicePurpose.realtime => s.svcRealtime,
    };

String _providerName(BuildContext context, AiProviderPreset preset) =>
    context.strings.localeName.startsWith('zh') ? preset.nameZh : preset.nameEn;

String? _availabilityLabel(AiServiceAvailability status, AppLocalizations s) =>
    switch (status) {
      AiServiceAvailability.restricted => s.svcRestricted,
      AiServiceAvailability.unknown => s.svcUnknown,
      AiServiceAvailability.available => null,
    };

String _failure(Object e, String fallback) =>
    e is AiFailure ? e.message : fallback;

Future<void> _openDocs(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return;
  try {
    final opened = await const MethodChannel(
      'org.hohu.momentai/provider_docs',
    ).invokeMethod<bool>('open', {'url': url});
    if (opened != false) return;
  } on PlatformException {
    /* The link can still be copied. */
  } on MissingPluginException {
    /* No system browser on this platform. */
  }
  if (!context.mounted) return;
  final s = context.strings;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(s.svcOfficialDocs),
      content: SelectableText(url),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(s.close)),
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: url));
            if (ctx.mounted) Navigator.pop(ctx);
          },
          child: Text(s.svcCopyLink),
        ),
      ],
    ),
  );
}

Future<bool> showAiAvailability(
  BuildContext context,
  AiProviderPreset preset,
  AiServiceAvailability status, {
  bool offerAnotherModel = false,
}) async {
  final s = context.strings;
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(
            _availabilityLabel(status, s) ?? _providerName(ctx, preset),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                status == AiServiceAvailability.restricted
                    ? s.svcRestrictedBody
                    : s.svcUnknownBody,
              ),
              if ((preset.regionUrl ?? preset.docsUrl).isNotEmpty)
                TextButton(
                  onPressed: () =>
                      _openDocs(ctx, preset.regionUrl ?? preset.docsUrl),
                  child: Text(s.svcOfficialDocs),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.close),
            ),
            if (offerAnotherModel)
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(s.switchModel),
              ),
          ],
        ),
      ) ??
      false;
}

class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({
    super.key,
    required this.services,
    this.bailian,
    this.initialPurpose,
  });
  final AiServices services;
  final BailianSettings? bailian;
  final AiServicePurpose? initialPurpose;
  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  AiCredentialCatalog _catalog = AiCredentialCatalog.empty();
  BailianSettings? get _speech =>
      widget.bailian ?? widget.services.speechSettings;
  bool _loading = true;
  String? _error;
  @override
  void initState() {
    super.initState();
    if (widget.initialPurpose == null) unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await _speech?.initialize();
      final catalog = await widget.services.credentials.read();
      if (mounted) {
        setState(() {
          _catalog = catalog;
          _loading = false;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _failure(e, l10n.couldNotReadSecureStorageUnlockYour265);
          _loading = false;
        });
      }
    }
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => page));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, purpose = widget.initialPurpose;
    if (purpose != null) {
      return _Directory(
        services: widget.services,
        speech: _speech,
        initialPurpose: purpose,
      );
    }
    final count = <String, int>{};
    for (final entry in _catalog.services) {
      count.update(
        entry.service.presetId,
        (n) => n + entry.service.models.length,
        ifAbsent: () => entry.service.models.length,
      );
    }
    for (final a in _speech?.accounts ?? const <BailianAccount>[]) {
      count.update(
        'dashscope',
        (n) => n + a.models.length,
        ifAbsent: () => a.models.length,
      );
    }
    void add() => _open(
      _Directory(
        services: widget.services,
        speech: _speech,
        initialPurpose: AiServicePurpose.all,
      ),
    );
    return Scaffold(
      appBar: settingsAppBar(
        context,
        s.svcManagement,
        actions: [
          IconButton(
            key: const Key('ai-add-service'),
            tooltip: s.svcAddProvider,
            onPressed: add,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: SettingsBody(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(ProductMetrics.gutter),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      TextButton(onPressed: _load, child: Text(s.retry)),
                    ],
                  ),
                ),
              )
            : count.isEmpty
            ? Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(ProductMetrics.gutter),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.hub_outlined,
                        color: context.productColors.primary,
                        size: 32,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        s.svcNoProviders,
                        textAlign: TextAlign.center,
                        style: context.productSectionTitle,
                      ),
                      const SizedBox(height: 12),
                      FilledButton(
                        key: const Key('ai-add-first-service'),
                        onPressed: add,
                        child: Text(s.svcAddProvider),
                      ),
                    ],
                  ),
                ),
              )
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  key: const Key('ai-settings-scroll'),
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(ProductMetrics.gutter),
                  children: [
                    SettingsGroup(
                      title: s.svcProviders,
                      children: [
                        for (final preset in count.keys.map(aiPreset))
                          SettingsNavigationRow(
                            key: Key('ai-vendor-${preset.id}'),
                            title: _providerName(context, preset),
                            value: [
                              s.svcConfiguredModels('${count[preset.id]}'),
                              ?_availabilityLabel(
                                widget.services.availability(preset.id),
                                s,
                              ),
                            ].join(' · '),
                            onTap: () => _open(
                              _VendorPage(
                                services: widget.services,
                                speech: _speech,
                                preset: preset,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
