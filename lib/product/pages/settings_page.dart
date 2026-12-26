import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/asr/post_transcription.dart';
import '../../core/models/local_model_manager.dart';
import '../../core/system/product_system_gateway.dart';
import '../../core/updates/update_controller.dart';
import '../../l10n/language_controller.dart';
import '../../l10n/language_picker.dart';
import '../ai_services.dart';
import '../app_coordinator.dart';
import '../appearance_preference.dart';
import '../home_preferences.dart';
import '../post_recording_ai_preference.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/settings_navigation_row.dart';
import 'ai_settings_page.dart';
import 'help_center_page.dart';
import 'local_models_page.dart';
import 'settings_ai_section.dart';
import 'update_page.dart';
import 'usage_details_page.dart';

class ProductSettingsPage extends StatelessWidget {
  const ProductSettingsPage({
    super.key,
    required this.coordinator,
    required this.updates,
    required this.onOpenStorage,
    required this.onOpenPrivacy,
    this.openDiagnostics,
    this.aiServices,
    this.localModelManager,
    this.postPreference,
    this.postRecordingAiPreference,
    this.homePreferences,
    this.appearancePreference,
    this.active = true,
  });

  final AppCoordinator coordinator;
  final UpdateController updates;
  final VoidCallback onOpenStorage;
  final VoidCallback onOpenPrivacy;
  final VoidCallback? openDiagnostics;
  final AiServices? aiServices;
  final LocalModelManager? localModelManager;
  final PostLanguagePreference? postPreference;
  final PostRecordingAiPreference? postRecordingAiPreference;
  final HomePreferences? homePreferences;
  final AppearancePreference? appearancePreference;
  final bool active;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return AnimatedBuilder(
      animation: Listenable.merge([
        coordinator,
        updates,
        ?localModelManager,
        ?postPreference,
        ?postRecordingAiPreference,
        ?homePreferences,
        ?appearancePreference,
        ?coordinator.bailian?.settings,
      ]),
      builder: (context, _) => Column(
        children: [
          AppBar(
            centerTitle: true,
            toolbarHeight: ProductMetrics.touchTarget,
            title: Text(l10n.settings),
          ),
          Expanded(
            child: SettingsBody(
              bottom: false,
              child: RefreshIndicator(
                onRefresh: coordinator.refresh,
                child: CustomScrollView(
                  key: const PageStorageKey('product-settings'),
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(
                        ProductMetrics.gutter,
                        ProductMetrics.itemGap,
                        ProductMetrics.gutter,
                        ProductMetrics.groupGap,
                      ),
                      sliver: SliverList.list(children: _contents(context)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _contents(BuildContext context) => [
    SettingsGroup(
      title: l10n.settingsPreferencesGroup,
      indent: SettingsGroup.labelInset,
      children: [
        if (appearancePreference case final preference?)
          SettingsNavigationRow(
            key: const Key('settings-appearance'),
            title: l10n.appearanceTitle,
            icon: Icons.contrast_outlined,
            value: _appearanceLabel(preference.mode),
            onTap: () => _pickAppearance(context, preference),
          ),
        if (LanguageScope.maybeOf(context) != null) const LanguagePicker(),
        if (homePreferences case final preferences?)
          SettingsSwitchRow(
            key: const Key('home-fab-setting'),
            title: l10n.homeFloatingRecorder,
            icon: Icons.mic_none_rounded,
            value: preferences.showRecorder,
            onChanged: (value) async {
              try {
                await preferences.setShowRecorder(value);
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(l10n.homeSavePreferenceError)),
                  );
                }
              }
            },
          ),
      ],
    ),
    SettingsGroup.gap,
    SettingsAiSection(
      services: aiServices,
      coordinator: coordinator,
      active: active,
      manager: localModelManager,
      openLocalModels: () => _openLocalModels(context),
      postPreference: postPreference,
      postRecordingAiPreference: postRecordingAiPreference,
    ),
    SettingsGroup.gap,
    SettingsGroup(
      title: l10n.privacyAndData,
      indent: SettingsGroup.labelInset,
      children: [
        SettingsNavigationRow(
          key: const Key('settings-storage'),
          icon: Icons.folder_outlined,
          title: l10n.storageManagement,
          value: _storageSummary(),
          onTap: onOpenStorage,
        ),
        if (aiServices case final services?)
          SettingsNavigationRow(
            key: const Key('settings-usage'),
            icon: Icons.bar_chart_rounded,
            title: l10n.usageDetails,
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => UsageDetailsPage(
                  services: services,
                  sessions: coordinator.sessionRepository,
                ),
              ),
            ),
          ),
        SettingsNavigationRow(
          key: const Key('settings-privacy'),
          icon: Icons.shield_outlined,
          title: l10n.privacyPermissions,
          value: _permissionSummary(),
          onTap: onOpenPrivacy,
        ),
      ],
    ),
    SettingsGroup.gap,
    SettingsGroup(
      indent: SettingsGroup.labelInset,
      children: [
        SettingsNavigationRow(
          key: const Key('settings-help'),
          icon: Icons.help_outline_rounded,
          title: l10n.helpCenter,
          onTap: () => _openHelp(context),
        ),
        SettingsNavigationRow(
          key: const Key('settings-about'),
          icon: Icons.info_outline_rounded,
          title: l10n.aboutProduct,
          value: updates.showBadge ? l10n.updatesReady : _versionLabel(),
          onTap: () => _openAbout(context),
        ),
      ],
    ),
    if (!kReleaseMode && openDiagnostics != null) ...[
      const SizedBox(height: ProductMetrics.groupGap),
      SettingsGroup(
        title: l10n.internalTools,
        children: [
          ListTile(
            key: const Key('open-diagnostics'),
            minTileHeight: 58,
            leading: const Icon(Icons.developer_mode_rounded),
            title: Text(l10n.developerConsole),
            subtitle: Text(l10n.faultInjectionAndStageValidationTools),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: openDiagnostics,
          ),
        ],
      ),
    ],
  ];

  String _appearanceLabel(ThemeMode mode) => switch (mode) {
    ThemeMode.system => l10n.languageSystem,
    ThemeMode.light => l10n.appearanceLight,
    ThemeMode.dark => l10n.appearanceDark,
  };

  Future<void> _pickAppearance(
    BuildContext context,
    AppearancePreference preference,
  ) async {
    final choice = await showPreferencePicker(
      context,
      title: l10n.appearanceTitle,
      keyPrefix: 'appearance',
      options: ThemeMode.values,
      selected: preference.mode,
      label: _appearanceLabel,
    );
    if (choice == null) return;
    try {
      await preference.select(choice);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.appearanceSaveFailed)));
      }
    }
  }

  Future<void> _openAbout(BuildContext context) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => AboutPage(updates: updates, version: _versionLabel()),
        ),
      );

  Future<void> _openHelp(BuildContext context) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => HelpCenterPage(
            actions: {
              'privacy': (l10n.privacyPermissions, onOpenPrivacy),
              'models': (
                l10n.deviceSpeechModels,
                () => _openLocalModels(context),
              ),
              'storage': (l10n.storageManagement, onOpenStorage),
              'about': (l10n.aboutProduct, () => _openAbout(context)),
              if (aiServices case final services?)
                'services': (
                  l10n.svcManagement,
                  () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => AiSettingsPage(
                        services: services,
                        bailian: coordinator.bailian?.settings,
                      ),
                    ),
                  ),
                ),
            },
          ),
        ),
      );

  String? _storageSummary() {
    if (coordinator.storageError != null) return l10n.couldNotRead;
    if (!coordinator.hasStorageOverview) return null;
    final storage = coordinator.storage;
    return storage.canStartRecording
        ? formatBytes(storage.appUsedBytes)
        : l10n.notEnoughSpaceForANewRecording;
  }

  String? _permissionSummary() {
    if (coordinator.systemError != null) return l10n.couldNotRead;
    return switch (coordinator.system.microphonePermission) {
      ProductPermissionStatus.denied => l10n.privacyMicrophoneDenied,
      ProductPermissionStatus.restricted => l10n.privacyMicrophoneRestricted,
      _ => null,
    };
  }

  Future<void> _openLocalModels(BuildContext context) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => LocalTranscriptionModelsPage(
          coordinator: coordinator,
          manager: localModelManager,
        ),
      ),
    );
  }

  String _versionLabel() {
    final version = coordinator.system.appVersion;
    if (version.isNotEmpty) return 'v$version';
    return coordinator.systemError == null
        ? l10n.loading797
        : l10n.couldNotRead;
  }
}
