import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/core/updates/app_release.dart';
import 'package:momentai/core/updates/update_controller.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/pages/update_page.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/widgets/settings_navigation_row.dart';

import 'support/acceptance_render.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/sessions.dart';

const _releases = [
  '0.2.5',
  '0.2.4',
  '0.2.3',
  '0.2.2',
  '0.2.1',
  '0.2.0',
  '0.1.0',
];

class _System extends FakeProductSystemGateway {
  @override
  Future<ProductSystemOverview> overview() async =>
      ProductSystemOverview.fromMap({
        'appVersion': _releases.first,
        'buildNumber': '1',
      });
}

void main() {
  test('offline history has one bilingual entry per version, newest first', () {
    final entries =
        (jsonDecode(File('assets/support/history.json').readAsStringSync())
                as List)
            .cast<Map>();
    final versions = entries
        .map((entry) => entry['version'] as String)
        .toList();
    final current = RegExp(
      r'^version: ([0-9.]+)\+',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1);
    expect(versions.first, current);
    expect(versions.toSet(), hasLength(versions.length));
    expect(versions, _releases);
    for (final entry in entries) {
      expect(entry.keys, unorderedEquals(['version', 'zh', 'en']));
      expect(entry['zh'], hasLength((entry['en'] as List).length));
      for (final language in ['zh', 'en']) {
        expect(entry[language], isNotEmpty);
        expect(
          entry[language],
          everyElement(
            isA<String>().having((line) => line.trim(), 'text', isNotEmpty),
          ),
        );
      }
    }
  });
  final output = Platform.environment['MOMENT_HELP_ACCEPTANCE_OUTPUT'];
  if (output != null) setUpAll(loadAcceptanceFonts);
  for (final width in [402, 320]) {
    final small = width == 320;
    final theme = buildProductTheme(
      brightness: small ? Brightness.dark : Brightness.light,
    );
    Future<void> mount(WidgetTester t, Widget child) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width.toDouble(), small ? 640 : 874);
      if (small) t.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpWidget(
        RepaintBoundary(key: acceptanceRenderBoundary, child: child),
      );
      await t.pumpAndSettle();
    }

    Future<void> save(WidgetTester t, String name) async {
      if (output != null) await saveAcceptanceFrame(t, output, width, name);
      expect(t.takeException(), isNull);
    }

    Future<void> tap(WidgetTester t, String key) async {
      final item = find.byKey(Key(key));
      await t.scrollUntilVisible(
        item.hitTestable(),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(item);
      await t.pumpAndSettle();
    }

    Widget about(
      UpdateController c, [
      String language = 'zh',
      String? installed,
    ]) => MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: Locale(language),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: output == null ? theme : acceptanceTheme(theme),
      home: AboutPage(updates: c, version: 'v${installed ?? _releases.first}'),
    );

    UpdateController ios() {
      final controller = UpdateController(
        platform: UpdatePlatform.ios,
        system: () => ProductSystemOverview.fromMap({
          'appVersion': _releases.first,
          'buildNumber': '1',
        }),
        busy: () => false,
      );
      addTearDown(controller.dispose);
      return controller;
    }

    testWidgets('no update uses one message and no switch footer at $width', (
      t,
    ) async {
      for (final state in [ReleaseStatus.current, ReleaseStatus.ahead]) {
        final c = ios()
          ..status = state
          ..automatic = state == ReleaseStatus.ahead;
        await mount(t, about(c));
        await save(t, c.automatic ? 'latest' : 'automatic-off');
        expect(find.text('当前是最新版本'), findsOneWidget);
        expect(find.byKey(const Key('update-offer')), findsNothing);
        expect(find.textContaining('每 24 小时'), findsNothing);
        expect(find.textContaining('自动检查已关闭'), findsNothing);
        final gap =
            t.getTopLeft(find.byKey(const Key('open-licenses'))).dy -
            t.getBottomLeft(find.byKey(const Key('auto-updates'))).dy;
        expect(gap, closeTo(SettingsGroup.gap.height!, 1));
      }
    });

    testWidgets('iPhone shows the complete offline product history at $width', (
      t,
    ) async {
      rootBundle.evict('assets/support/history.json');
      await mount(t, about(ios()));
      await tap(t, 'release-notes');
      await save(t, 'ios-history');
      for (final version in _releases) {
        await t.scrollUntilVisible(
          find.text('v$version'),
          140,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('v$version'), findsOneWidget);
      }
    });

    testWidgets('check failure belongs to the check action at $width', (
      t,
    ) async {
      final c = ios()..issue = UpdateIssue.check;
      await mount(t, about(c));
      await save(t, 'check-error');
      expect(
        find.descendant(
          of: find.byKey(const Key('check-updates')),
          matching: find.text(l10n.updatesError),
        ),
        findsOneWidget,
      );
      expect(find.text(l10n.updatesCurrent), findsNothing);
    });

    testWidgets('offline help search, related settings and history at $width', (
      t,
    ) async {
      await mount(
        t,
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          system: _System(),
          theme: output == null ? theme : acceptanceTheme(theme),
        ),
      );
      await t.tap(find.text('设置').last);
      await t.pumpAndSettle();
      // Each test has a separate fake async zone.
      for (final name in ['guide', 'history']) {
        rootBundle.evict('assets/support/$name.json');
      }
      await tap(t, 'settings-help');
      await save(t, 'help');
      final search = find.byKey(const Key('help-search'));
      await t.enterText(search, 'xyz123');
      await t.pumpAndSettle();
      expect(find.text(l10n.helpEmpty), findsOneWidget);
      const automaticQuery = '自动更新';
      const backupQuery = '更新时';
      await t.enterText(search, automaticQuery);
      await t.pumpAndSettle();
      expect(find.text('如何关闭自动检查更新？'), findsOneWidget);
      await t.enterText(search, backupQuery);
      await t.pumpAndSettle();
      await t.tap(find.text('更新时怎样保留录音？'));
      await t.pumpAndSettle();
      await save(t, 'article');
      await tap(t, 'help-go');
      expect(find.text('v${_releases.first}'), findsOneWidget);
      await save(t, 'about');
      await tap(t, 'release-notes');
      await save(t, 'history');
      expect(find.text('v${_releases.first}'), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      }
      expect(t.widget<TextField>(search).controller!.text, backupQuery);
    });
    UpdateController offer(UpdatePlatform platform) {
      final android = platform == UpdatePlatform.android;
      final c =
          UpdateController(
              platform: platform,
              system: () => const ProductSystemOverview.empty(),
              busy: () => false,
            )
            ..direct = android
            ..status = ReleaseStatus.available
            ..release = AppRelease.parse(
              jsonEncode({
                'schemaVersion': 1,
                'platform': platform.name,
                'version': '0.2.3',
                'priority': 'normal',
                'releaseNotes': {
                  'zh-CN': ['改进录音'],
                  'en': ['Improved recording recovery.'],
                },
                if (!android)
                  'appId': '6800544272'
                else ...{
                  'buildNumber': 16,
                  'minSdk': 24,
                  'download': {
                    'abi': 'arm64-v8a',
                    'url':
                        'https://mdl.hohux.com/android/0.2.3/MomentAI-0.2.3-android-arm64.apk',
                    'size': 80683788,
                    'sha256': 'a' * 64,
                  },
                },
              }),
              platform,
            );
      addTearDown(c.dispose);
      return c;
    }

    for (final (stage, issue, label) in [
      (UpdateStage.idle, null, '下载更新'),
      (UpdateStage.idle, UpdateIssue.invalid, '重新下载'),
      (UpdateStage.ready, UpdateIssue.permission, '去设置允许安装'),
      (UpdateStage.ready, null, '立即安装'),
      (UpdateStage.paused, UpdateIssue.download, '重新校验'),
      (UpdateStage.downloading, null, '暂停下载'),
    ]) {
      testWidgets('Android compact action $label at $width', (t) async {
        final c = offer(UpdatePlatform.android)
          ..stage = stage
          ..issue = issue;
        if (stage == UpdateStage.paused) c.downloaded = c.release!.bytes;
        if (stage == UpdateStage.downloading) c.downloaded = 17 * 1024 * 1024;
        await mount(t, about(c, 'zh', '0.2.2'));
        await tap(t, 'update-offer');
        await save(t, 'offer-zh-${stage.name}-${issue?.name ?? "normal"}');
        expect(
          find.text(issue == UpdateIssue.invalid ? '校验未通过' : '新版本'),
          findsOneWidget,
        );
        expect(find.textContaining('77 MB'), findsOneWidget);
        expect(find.textContaining('构建号'), findsNothing);
        expect(find.textContaining('改进录音'), findsNothing);
        expect(find.textContaining('备份'), findsNothing);
        expect(find.textContaining('校验失败'), findsNothing);
        expect(find.text(label).hitTestable(), findsOneWidget);
        if (issue == UpdateIssue.invalid) {
          expect(find.text('浏览器下载'), findsNothing);
          expect(find.text('立即安装'), findsNothing);
        }
        if (stage == UpdateStage.downloading) {
          expect(find.textContaining('17 MB / 77 MB'), findsOneWidget);
        }
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.byKey(const Key('update-primary')), findsNothing);
      });
    }

    for (final (platform, paused) in [
      for (final platform in UpdatePlatform.values) (platform, false),
      (UpdatePlatform.android, true),
    ]) {
      final scenario = paused ? 'android-paused' : platform.name;
      testWidgets('English $scenario offer at $width', (t) async {
        final android = platform == UpdatePlatform.android;
        final c = offer(platform);
        if (paused) {
          c.stage = UpdateStage.paused;
          c.downloaded = 1024;
        }
        await mount(t, about(c, 'en', '0.2.2'));
        if (paused) {
          final check = t.widget<SettingsNavigationRow>(
            find.byKey(const Key('check-updates')),
          );
          expect(check.onTap, isNotNull);
          await save(t, 'about-paused');
        }
        await tap(t, 'update-offer');
        await save(t, 'offer-$scenario');
        final en = lookupAppLocalizations(const Locale('en'));
        expect(
          find.text(
            paused
                ? en.updatesResume
                : android
                ? en.updatesDownload
                : en.updatesOpenStore,
          ),
          findsOneWidget,
        );
        expect(
          find.text(en.updatesBrowser),
          android ? findsOneWidget : findsNothing,
        );
        expect(find.text('Improved recording recovery.'), findsNothing);
        expect(find.textContaining('Build'), findsNothing);
        expect(find.textContaining('v0.2.3'), findsWidgets);
        expect(
          find.textContaining('77 MB'),
          android ? findsOneWidget : findsNothing,
        );
        expect(find.textContaining('Back up'), findsNothing);
        await t.ensureVisible(find.text(en.updatesSkip));
        await t.pumpAndSettle();
        await t.tap(find.text(en.updatesSkip));
        await t.pumpAndSettle();
        expect(find.byKey(const Key('update-offer')), findsNothing);
        expect(find.byKey(const Key('check-updates')), findsOneWidget);
        expect(c.downloaded, 0);
        if (paused) return;
        rootBundle.evict('assets/support/history.json');
        await tap(t, 'release-notes');
        await save(t, 'history-en-${platform.name}');
        for (final version in ['v0.2.1', 'v0.2.0']) {
          await t.scrollUntilVisible(
            find.text(version),
            140,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text(version), findsOneWidget);
        }
        expect(
          find.textContaining('Import audio, transcribe locally'),
          findsOneWidget,
        );
      });
    }
  }
}
