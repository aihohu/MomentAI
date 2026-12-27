import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/updates/app_release.dart';
import '../../core/updates/update_controller.dart';
import '../../l10n/app_localization.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/settings_navigation_row.dart';

Future<void> openSupportLink(BuildContext context, String url) async {
  try {
    await const MethodChannel(
      'org.hohu.momentai/provider_docs',
    ).invokeMethod<void>('open', {'url': url});
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.strings.updatesOpenFailed)),
      );
    }
  }
}

String _message(AppLocalizations s, UpdateIssue issue) => switch (issue) {
  UpdateIssue.check => s.updatesError,
  UpdateIssue.download => s.updatesBrowserFailure,
  UpdateIssue.invalid => s.updatesInvalid,
  UpdateIssue.permission => s.updatesPermission,
  UpdateIssue.install => s.updatesInstallFailed,
  UpdateIssue.busy => s.updatesBusy,
  UpdateIssue.preferences => s.updatesPrefError,
};

String? _status(AppLocalizations s, UpdateController c) {
  if (c.stage == UpdateStage.checking) return s.updatesChecking;
  if (c.issue == UpdateIssue.check) return s.updatesError;
  if (c.issue == UpdateIssue.busy) return s.updatesBusy;
  return switch (c.status) {
    ReleaseStatus.current || ReleaseStatus.ahead => s.updatesCurrent,
    ReleaseStatus.available || null => null,
    ReleaseStatus.incompatible => s.updatesUnsupported,
  };
}

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, required this.updates, required this.version});
  final UpdateController updates;
  final String version;

  Future<void> _check(BuildContext context) async {
    if (updates.working) return;
    await updates.check(manual: true);
    if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (updates.available &&
        updates.issue != UpdateIssue.check &&
        !updates.busy()) {
      await showUpdateSheet(context, updates);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final lang = s.localeName.startsWith('zh') ? '' : 'en/';
    final colors = context.productColors;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      key: const Key('settings-about-page'),
      appBar: settingsAppBar(context, s.aboutProduct),
      body: SettingsBody(
        child: ListenableBuilder(
          listenable: updates,
          builder: (ctx, child) => ListView(
            padding: const EdgeInsets.symmetric(
              horizontal: ProductMetrics.gutter,
              vertical: ProductMetrics.itemGap,
            ),
            children: [
              Icon(
                Icons.graphic_eq_rounded,
                size: ProductMetrics.touchTarget,
                color: colors.primary,
              ),
              const SizedBox(height: ProductMetrics.inlineGap),
              Text(
                'MomentAI',
                textAlign: TextAlign.center,
                style: text.titleLarge,
              ),
              GestureDetector(
                key: const Key('about-version'),
                onLongPress: () async {
                  final number = updates.system().buildNumber;
                  await Clipboard.setData(
                    ClipboardData(text: 'MomentAI $version ($number)'),
                  );
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(s.updatesCopy)));
                  }
                },
                behavior: HitTestBehavior.opaque,
                child: Container(
                  alignment: Alignment.center,
                  constraints: const BoxConstraints(
                    minHeight: ProductMetrics.touchTarget,
                  ),
                  child: Text(
                    version,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              SettingsGroup.gap,
              SettingsGroup(
                indent: SettingsGroup.labelInset,
                children: [
                  if (updates.available &&
                      updates.stage != UpdateStage.checking &&
                      (updates.showBadge || updates.stage != UpdateStage.idle))
                    SettingsNavigationRow(
                      key: const Key('update-offer'),
                      title: switch (updates.stage) {
                        UpdateStage.downloading => s.updatesDownloading,
                        UpdateStage.verifying => s.updatesVerify,
                        UpdateStage.paused => s.updatesPaused,
                        UpdateStage.ready => s.updatesDownloaded,
                        UpdateStage.installing => s.updatesInstalling,
                        _ => s.updatesReady,
                      },
                      icon: Icons.download_rounded,
                      value: 'v${updates.release!.version}',
                      onTap: () => showUpdateSheet(ctx, updates),
                    ),
                  if (!updates.working || updates.stage == UpdateStage.checking)
                    SettingsNavigationRow(
                      key: const Key('check-updates'),
                      title: s.updatesCheck,
                      icon: Icons.system_update_alt_rounded,
                      value: _status(s, updates),
                      onTap: updates.working ? null : () => _check(ctx),
                    ),
                  SettingsNavigationRow(
                    key: const Key('release-notes'),
                    title: s.updatesLog,
                    icon: Icons.history_rounded,
                    onTap: () => Navigator.of(ctx).push<void>(
                      MaterialPageRoute(
                        builder: (_) => const ReleaseNotesPage(),
                      ),
                    ),
                  ),
                  SettingsSwitchRow(
                    key: const Key('auto-updates'),
                    title: s.updatesAutomatic,
                    icon: Icons.autorenew_rounded,
                    value: updates.automatic,
                    onChanged: (value) async {
                      await updates.setAutomatic(value);
                      if (ctx.mounted &&
                          updates.issue == UpdateIssue.preferences) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(s.updatesPrefError)),
                        );
                      }
                    },
                  ),
                ],
              ),
              SettingsGroup.gap,
              SettingsGroup(
                indent: SettingsGroup.labelInset,
                children: [
                  SettingsNavigationRow(
                    key: const Key('open-licenses'),
                    icon: Icons.description_outlined,
                    title: s.aboutLicenses,
                    onTap: () => showLicensePage(
                      context: ctx,
                      applicationName: 'MomentAI',
                      applicationLegalese:
                          'Copyright 2026 MomentAI contributors.\nLogo © 2026 hohu.org.',
                    ),
                  ),
                  SettingsNavigationRow(
                    title: s.helpPolicy,
                    icon: Icons.shield_outlined,
                    onTap: () => openSupportLink(
                      ctx,
                      'https://moment.hohu.org/${lang}privacy/',
                    ),
                  ),
                  SettingsNavigationRow(
                    title: s.helpWebsite,
                    icon: Icons.language_rounded,
                    onTap: () =>
                        openSupportLink(ctx, 'https://moment.hohu.org/$lang'),
                  ),
                  SettingsNavigationRow(
                    title: 'GitHub',
                    icon: Icons.code_rounded,
                    onTap: () => openSupportLink(
                      ctx,
                      'https://github.com/aihohu/MomentAI',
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

class ReleaseNotesPage extends StatefulWidget {
  const ReleaseNotesPage({super.key});
  @override
  State<ReleaseNotesPage> createState() => _ReleaseNotesPageState();
}

class _ReleaseNotesPageState extends State<ReleaseNotesPage> {
  late final _history = rootBundle
      .loadString('assets/support/history.json')
      .then((raw) => (jsonDecode(raw) as List).cast<Map<String, dynamic>>());
  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final zh = s.localeName.startsWith('zh');
    return Scaffold(
      appBar: settingsAppBar(context, s.updatesLog),
      body: SettingsBody(
        child: FutureBuilder(
          future: _history,
          builder: (ctx, snap) {
            if (snap.hasError) return Center(child: Text(s.updatesLogError));
            if (!snap.hasData) {
              return const Center(child: CircularProgressIndicator.adaptive());
            }
            // Product history is shared. Only the update offer is platform-specific.
            final entries = snap.requireData;
            return ListView.separated(
              padding: const EdgeInsets.symmetric(
                horizontal: ProductMetrics.gutter,
                vertical: ProductMetrics.itemGap,
              ),
              itemCount: entries.length,
              separatorBuilder: (_, _) =>
                  const Divider(height: ProductMetrics.gutter * 2),
              itemBuilder: (context, index) {
                final entry = entries[index];
                final notes = (entry[zh ? 'zh' : 'en'] as List).cast<String>();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        'v${entry['version']}',
                        style: ctx.productSectionTitle.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    for (final line in notes)
                      Padding(
                        padding: const EdgeInsets.only(
                          top: ProductMetrics.inlineGap,
                        ),
                        child: Text(line, style: ctx.productReadingBody),
                      ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

Future<void> showUpdateSheet(BuildContext context, UpdateController updates) =>
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _UpdateSheet(controller: updates),
    );

class _UpdateSheet extends StatelessWidget {
  const _UpdateSheet({required this.controller});
  final UpdateController controller;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final text = Theme.of(context).textTheme;
    final colors = context.productColors;
    final c = controller;
    final android = c.platform == UpdatePlatform.android;
    return ListenableBuilder(
      listenable: c,
      builder: (ctx, _) {
        final item = c.release;
        if (item == null) return const SizedBox.shrink();
        final downloading = c.stage == UpdateStage.downloading;
        final paused = c.stage == UpdateStage.paused;
        final ready = c.stage == UpdateStage.ready;
        final notes =
            item.notes[s.localeName.startsWith('zh') ? 'zh-CN' : 'en']!;
        Future<void> openBrowser() async {
          if (c.busy()) {
            ScaffoldMessenger.of(
              ctx,
            ).showSnackBar(SnackBar(content: Text(s.updatesBusy)));
            return;
          }
          await openSupportLink(ctx, item.apk!.toString());
        }

        Future<void> openStore() async {
          try {
            if (c.busy()) {
              ScaffoldMessenger.of(
                ctx,
              ).showSnackBar(SnackBar(content: Text(s.updatesBusy)));
              return;
            }
            await c.channel.invokeMethod<void>('store');
          } catch (_) {
            if (ctx.mounted) {
              await openSupportLink(
                ctx,
                'https://apps.apple.com/app/id6800544272',
              );
            }
          }
        }

        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              ProductMetrics.gutter,
              0,
              ProductMetrics.gutter,
              ProductMetrics.itemGap,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.updatesReady, style: text.titleLarge),
                const SizedBox(height: ProductMetrics.compactGap),
                Text(
                  android
                      ? 'v${item.version}  ·  ${s.updatesBuild} ${item.build}  ·  ${formatBytes(item.bytes)}'
                      : 'v${item.version}',
                  style: text.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: ProductMetrics.itemGap),
                for (final note in notes)
                  Padding(
                    padding: const EdgeInsets.only(
                      bottom: ProductMetrics.inlineGap,
                    ),
                    child: Text(note, style: ctx.productReadingBody),
                  ),
                Text(
                  android ? s.updatesBackup : s.updatesAppStoreHint,
                  style: text.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (downloading ||
                    paused ||
                    c.stage == UpdateStage.verifying) ...[
                  SettingsGroup.gap,
                  LinearProgressIndicator(value: c.downloaded / item.bytes),
                  const SizedBox(height: ProductMetrics.inlineGap),
                  Text(
                    '${formatBytes(c.downloaded)} / ${formatBytes(item.bytes)}',
                    style: text.bodyMedium,
                  ),
                ],
                if (ready)
                  Text(
                    s.updatesDownloaded,
                    style: text.titleMedium?.copyWith(color: colors.primary),
                  ),
                if (c.issue case final error?)
                  Padding(
                    padding: const EdgeInsets.only(top: ProductMetrics.itemGap),
                    child: Text(
                      _message(s, error),
                      style: text.bodyMedium?.copyWith(color: colors.error),
                    ),
                  ),
                const SizedBox(height: ProductMetrics.gutter),
                FilledButton(
                  key: const Key('update-primary'),
                  onPressed: !android
                      ? openStore
                      : !c.direct
                      ? openBrowser
                      : downloading
                      ? c.pause
                      : c.working
                      ? null
                      : ready
                      ? c.install
                      : c.download,
                  child: Text(
                    !android
                        ? s.updatesOpenStore
                        : !c.direct
                        ? s.updatesBrowser
                        : switch (c.stage) {
                            UpdateStage.ready => s.updatesInstall,
                            UpdateStage.installing => s.updatesInstalling,
                            UpdateStage.downloading => s.updatesPause,
                            UpdateStage.paused => s.updatesResume,
                            UpdateStage.verifying => s.updatesVerify,
                            _ => s.updatesDownload,
                          },
                  ),
                ),
                if (android &&
                    c.direct &&
                    !c.working &&
                    c.issue != UpdateIssue.invalid)
                  TextButton(
                    onPressed: openBrowser,
                    child: Text(s.updatesBrowser),
                  ),
                if (!c.working && !ready && !item.important)
                  TextButton(
                    onPressed: () {
                      c.dismiss(skip: true);
                      Navigator.pop(ctx);
                    },
                    child: Text(s.updatesSkip),
                  ),
                TextButton(
                  onPressed: () {
                    c.dismiss();
                    Navigator.pop(ctx);
                  },
                  child: Text(
                    downloading
                        ? s.updatesBackground
                        : ready || paused
                        ? s.updatesContinue
                        : s.updatesLater,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
