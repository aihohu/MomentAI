import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/asr/speech_usage.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/main.dart';
import 'package:momentai/poc/poc_bridge.dart' show NativePoCBridge;
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/appearance_preference.dart';
import 'package:momentai/product/product_theme.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/ai.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/sessions.dart';

void main() {
  final storageOutput =
      Platform.environment['MOMENT_STORAGE_ACCEPTANCE_OUTPUT'];
  final privacyOutput =
      Platform.environment['MOMENT_PRIVACY_ACCEPTANCE_OUTPUT'];
  final usageOutput = Platform.environment['MOMENT_USAGE_ACCEPTANCE_OUTPUT'];
  if (storageOutput != null || privacyOutput != null || usageOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  for (final width in [390, 320]) {
    testWidgets(
      'service usage distinguishes empty, unknown and deduplicated retries at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        Finder fact(String label) => find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == label,
        );
        final workspace = ShellAiDocument();
        final linked = ShellAiDocument();
        var failRead = false;
        final speech = <SpeechUsage>[];
        final services = AiServices(
          credentials: ShellCredentials(),
          provider: UnusedProvider(),
          chatDocumentStore: workspace,
          readSpeechUsage: (_) => Stream.fromIterable(speech),
          documentStore: (_) {
            if (failRead) throw const FormatException();
            return linked;
          },
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(),
              FakeCaptureGateway(),
              aiServices: services,
              theme: usageOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await openSettingsItem(tester, 'settings-usage');
        expect(find.text(l10n.usageNoRequests), findsOneWidget);
        expect(find.text(l10n.usageNoSpeechReceipts), findsNothing);
        if (usageOutput != null) {
          await saveAcceptanceFrame(tester, usageOutput, width, 'empty');
        }
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        final entry = AiRun(
          id: 'summary-1',
          kind: AiRunKind.summary,
          status: AiRunStatus.failed,
          question: '',
          text: '',
          sourceFingerprint: '',
          textLayer: '',
          hasGaps: false,
          model: 'demo-text-model',
          endpoint: 'https://api.deepseek.com',
          createdAt: DateTime(2026, 11, 27, 10, 8),
        );
        final retry = AiRun(
          id: 'summary-2',
          kind: AiRunKind.summary,
          status: AiRunStatus.complete,
          question: '',
          text: '',
          sourceFingerprint: '',
          textLayer: '',
          hasGaps: false,
          model: 'demo-text-model',
          endpoint: 'https://api.deepseek.com',
          createdAt: DateTime(2026, 11, 27, 10, 9),
          totalTokens: 554,
        );
        speech.add(
          SpeechUsage(
            id: 'attempt-1',
            startedAt: DateTime(2026, 11, 27, 10, 2),
            sentSamples: 2064000,
            status: SpeechAttemptStatus.failed,
          ),
        );
        workspace.last = AiDocument(aiChatWorkspaceId, [entry, retry]);
        linked.last = AiDocument('record', [retry]);
        failRead = true;
        await tester.tap(find.byKey(const Key('settings-usage')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.usagePartial), findsOneWidget);
        failRead = false;
        await tester.tap(find.text(l10n.retry));
        await tester.pumpAndSettle();
        expect(find.text(l10n.usagePartial), findsNothing);
        expect(fact('${l10n.usageRequests} · 2'), findsOneWidget);
        expect(fact('${l10n.usageMissing} · 1'), findsNWidgets(2));
        expect(fact('${l10n.usageTokens} · 554'), findsOneWidget);
        await tester.tap(find.text('DeepSeek'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('usage-attempt-summary-2')),
          findsOneWidget,
        );
        expect(find.textContaining(l10n.failed), findsOneWidget);
        if (usageOutput != null) {
          await saveAcceptanceFrame(tester, usageOutput, width, 'retry');
        }
        await tester.tap(find.text('DeepSeek'));
        await tester.pumpAndSettle();
        final provider = find.text(l10n.bailianSpeech);
        await tester.ensureVisible(provider);
        await tester.tap(provider);
        await tester.pumpAndSettle();
        final task = find.byKey(const Key('usage-speech-attempt-1'));
        await tester.ensureVisible(task);
        await tester.pumpAndSettle();
        final detail = find.descendant(
          of: task,
          matching: fact('${l10n.usageAudioSent} · 129 s'),
        );
        expect(detail, findsOneWidget);
        expect(
          find.descendant(
            of: task,
            matching: fact('${l10n.usageAudioReported} · ${l10n.usageUnknown}'),
          ),
          findsOneWidget,
        );
        if (usageOutput != null) {
          await saveAcceptanceFrame(tester, usageOutput, width, 'speech');
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final width in [390, 320]) {
    testWidgets(
      'storage management confirms only the selected records at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final repo = _StorageTestRepository();
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              repo,
              FakeCaptureGateway(),
              theme: storageOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await openSettingsItem(tester, 'settings-storage');
        Future<void> shot(String name) async {
          if (storageOutput != null) {
            await saveAcceptanceFrame(tester, storageOutput, width, name);
          }
        }

        expect(find.text('286 MB'), findsOneWidget);
        await shot('overview');
        await _tapStorage(tester, 'storage-manage-recordings');
        await _tapStorage(tester, 'storage-record-r1');
        await _tapStorage(tester, 'storage-record-r2');
        await shot('selection');
        await _tapStorage(tester, 'storage-delete-selected');
        final sheet = find.byKey(const Key('storage-confirm-sheet'));
        for (final title in ['周五产品访谈', '用户访谈 · 第二轮']) {
          expect(
            find.descendant(of: sheet, matching: find.text(title)),
            findsOneWidget,
          );
        }
        expect(
          find.descendant(of: sheet, matching: find.text('英语练习')),
          findsNothing,
        );
        await shot('confirm');
        await _tapStorage(tester, 'storage-cancel-delete');
        expect(repo.deleteCount, 0);
        await _tapStorage(tester, 'storage-delete-selected');
        await _tapStorage(tester, 'storage-confirm-delete');
        expect(repo.items.map((s) => s.sessionId), ['r3', 'r4', 'r5']);
        expect(repo.deleteCount, 2);
        expect(find.text('259 MB'), findsOneWidget);
        expect(
          find.byKey(const Key('storage-manage-recordings')),
          findsOneWidget,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings-storage')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'storage management retries the remaining selection after a partial deletion',
    (tester) async {
      final repo = _StorageTestRepository()..failId = 'r2';
      await tester.pumpWidget(productTestApp(repo, FakeCaptureGateway()));
      await tester.pumpAndSettle();
      await openSettingsItem(tester, 'settings-storage');
      for (final key in [
        'storage-manage-recordings',
        'storage-record-r1',
        'storage-record-r2',
        'storage-delete-selected',
        'storage-confirm-delete',
      ]) {
        await _tapStorage(tester, key);
      }
      expect(repo.items.map((s) => s.sessionId), ['r2', 'r3', 'r4', 'r5']);
      expect(find.byKey(const Key('storage-delete-partial')), findsOneWidget);
      repo.failId = null;
      await _tapStorage(tester, 'storage-delete-selected');
      final sheet = find.byKey(const Key('storage-confirm-sheet'));
      expect(
        find.descendant(of: sheet, matching: find.text('周五产品访谈')),
        findsNothing,
      );
      expect(
        find.descendant(of: sheet, matching: find.text('用户访谈 · 第二轮')),
        findsOneWidget,
      );
      await _tapStorage(tester, 'storage-confirm-delete');
      expect(repo.items.map((s) => s.sessionId), ['r3', 'r4', 'r5']);
      expect(repo.deleteCount, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'storage management refresh failure after deletion never repeats the deletion',
    (tester) async {
      final repo = _StorageTestRepository();
      await tester.pumpWidget(productTestApp(repo, FakeCaptureGateway()));
      await tester.pumpAndSettle();
      await openSettingsItem(tester, 'settings-storage');
      for (final key in [
        'storage-manage-recordings',
        'storage-record-r1',
        'storage-delete-selected',
      ]) {
        await _tapStorage(tester, key);
      }
      repo.failStorage = true;
      await _tapStorage(tester, 'storage-confirm-delete');
      expect(repo.items.map((s) => s.sessionId), ['r2', 'r3', 'r4', 'r5']);
      expect(find.byKey(const Key('storage-delete-partial')), findsNothing);
      expect(find.text('286 MB'), findsNothing);
      expect(find.text('0 B'), findsNothing);
      repo.failStorage = false;
      await _tapStorage(tester, 'storage-retry');
      expect(find.text('282 MB'), findsOneWidget);
      expect(repo.deleteCount, 1);
    },
  );

  testWidgets(
    'storage management scrolls a long confirmation and backs out without deleting',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = _StorageTestRepository();
      final longTitle = List.filled(15, '同一场长访谈的分段文字').join();
      repo.items[0] = copySummary(repo.items[0], title: longTitle);
      await tester.pumpWidget(productTestApp(repo, FakeCaptureGateway()));
      await tester.pumpAndSettle();
      await openSettingsItem(tester, 'settings-storage');
      await _tapStorage(tester, 'storage-manage-recordings');
      await _tapStorage(tester, 'storage-record-r1');
      await _tapStorage(tester, 'storage-record-r2');
      await _tapStorage(tester, 'storage-delete-selected');
      final sheet = find.byKey(const Key('storage-confirm-sheet'));
      final list = find
          .descendant(of: sheet, matching: find.byType(Scrollable))
          .first;
      final lastName = find.descendant(
        of: sheet,
        matching: find.text('用户访谈 · 第二轮'),
      );
      await tester.scrollUntilVisible(lastName, 180, scrollable: list);
      await tester.pumpAndSettle();
      await tester.ensureVisible(lastName);
      await tester.pumpAndSettle();
      expect(lastName.hitTestable(), findsOneWidget);
      expect(
        find.byKey(const Key('storage-confirm-delete')).hitTestable(),
        findsOneWidget,
      );
      await _tapStorage(tester, 'storage-cancel-delete');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('storage-manage-recordings')),
        findsOneWidget,
      );
      expect(repo.deleteCount, 0);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('low space on home opens storage management and returns home', (
    tester,
  ) async {
    final repo = _StorageTestRepository()..lowSpace = true;
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(productTestApp(repo, capture));
    await tester.pumpAndSettle();
    await _tapStorage(tester, 'product-primary-action');
    expect(find.text(l10n.notEnoughStorageToStart), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, l10n.storageManagement));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('storage-management-page')), findsOneWidget);
    expect(find.text('36 MB'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('product-primary-action')).hitTestable(),
      findsOneWidget,
    );
    expect(capture.startTitles, isEmpty);
  });

  testWidgets(
    'About shows the version and restores settings after offline licenses',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 640);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        productTestApp(FakeSessionRepository(), FakeCaptureGateway()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      final about = find.byKey(const Key('settings-about'));
      await tester.scrollUntilVisible(about.hitTestable(), 200);
      final settingsScroll = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byKey(const PageStorageKey('product-settings')),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      final positionBefore = settingsScroll.pixels;
      expect(positionBefore, greaterThan(0));
      expect(
        find.descendant(of: about, matching: find.text('v1.0.0')),
        findsOneWidget,
      );
      await tester.tap(about);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-about-page')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('about-version')),
          matching: find.text('v1.0.0'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('open-licenses')));
      await tester.pumpAndSettle();
      expect(find.byType(LicensePage), findsOneWidget);
      expect(find.textContaining('Logo © 2026 hohu.org.'), findsOneWidget);
      await tester.tap(find.byType(BackButton).hitTestable());
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('open-licenses')).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.byType(BackButton).hitTestable());
      await tester.pumpAndSettle();
      expect(about.hitTestable(), findsOneWidget);
      expect(settingsScroll.pixels, closeTo(positionBefore, 0.5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('appearance switches the app in place and follows iOS again', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 34);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final preference = _MemoryAppearance();
    await tester.pumpWidget(
      MomentAIApp(
        bridge: NativePoCBridge(),
        sessionRepository: FakeSessionRepository(),
        captureGateway: FakeCaptureGateway(),
        systemGateway: FakeProductSystemGateway(),
        appearancePreference: preference,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(NavigationDestination).last);
    await tester.pumpAndSettle();
    final row = find.byKey(const Key('settings-appearance'));
    Brightness brightness() => Theme.of(tester.element(row)).brightness;
    Future<void> choose(ThemeMode mode) async {
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('appearance-${mode.name}')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        mode,
      );
      expect(row.hitTestable(), findsOneWidget);
      final layer = tester.binding.renderViews.single.debugLayer!;
      final status = layer.find<SystemUiOverlayStyle>(const Offset(195, 20));
      final navigation = layer.find<SystemUiOverlayStyle>(
        const Offset(195, 827),
      );
      final icons = brightness() == Brightness.dark
          ? Brightness.light
          : Brightness.dark;
      expect(status?.statusBarBrightness, brightness());
      expect(status?.statusBarIconBrightness, icons);
      expect(navigation?.systemNavigationBarIconBrightness, icons);
    }

    await choose(ThemeMode.dark);
    expect(brightness(), Brightness.dark);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await choose(ThemeMode.light);
    expect(brightness(), Brightness.light);
    await choose(ThemeMode.system);
    expect(brightness(), Brightness.dark);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
  });

  for (final (width, language) in [(390, 'zh'), (320, 'zh'), (402, 'en')]) {
    testWidgets(
      'privacy page shows both device states without prompting at ${width}px',
      (tester) async {
        setApplicationLanguage(language);
        addTearDown(() => setApplicationLanguage('zh'));
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final system = FakeProductSystemGateway(
          microphonePermission: ProductPermissionStatus.authorized,
          cameraPermission: ProductPermissionStatus.notDetermined,
        );
        final capture = FakeCaptureGateway();
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(),
              capture,
              system: system,
              theme: privacyOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await openSettingsItem(tester, 'settings-privacy');
        expect(
          find.byKey(const Key('privacy-permissions-page')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('product-microphone-permission')),
            matching: find.text(l10n.allowed),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('product-camera-permission')),
          findsOneWidget,
        );
        expect(system.requestedPermissions, isEmpty);
        expect(capture.startTitles, isEmpty);
        expect(capture.cameraCount, 0);
        if (privacyOutput != null) {
          await saveAcceptanceFrame(tester, privacyOutput, width, 'overview');
        }
        system.microphonePermission = ProductPermissionStatus.unknown;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('privacy-retry')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('product-camera-permission')),
            matching: find.text(l10n.askWhenUsed),
          ),
          findsOneWidget,
        );
        if (privacyOutput != null) {
          await saveAcceptanceFrame(tester, privacyOutput, width, 'unknown');
        }
        final data = find.text(l10n.recordingsAreSavedOnThisDeviceBy);
        await tester.scrollUntilVisible(data, 160);
        await tester.ensureVisible(
          find.text(l10n.informParticipantsAndObtainConsentBeforeRecording),
        );
        final context = find.text(l10n.privacyAiContext);
        await tester.ensureVisible(context);
        await tester.pumpAndSettle();
        expect(context.hitTestable(), findsOneWidget);
        expect(
          l10n.privacyAiContext,
          contains(language == 'zh' ? '6 轮' : '6 recent exchanges'),
        );
        expect(find.text(l10n.privacyAutomaticSummary), findsOneWidget);
        final switching = find.text(l10n.privacyModelSwitch);
        await tester.ensureVisible(switching);
        await tester.pumpAndSettle();
        expect(switching.hitTestable(), findsOneWidget);
        expect(
          l10n.privacyModelSwitch,
          contains(language == 'zh' ? '云端' : 'cloud'),
        );
        expect(
          l10n.privacyModelSwitch,
          contains(language == 'zh' ? '新建对话' : 'new conversation'),
        );
        if (privacyOutput != null) {
          await saveAcceptanceFrame(tester, privacyOutput, width, 'data');
        }
        expect(system.requestedPermissions, isEmpty);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings-privacy')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'home denied microphone opens privacy and returns without recording',
    (tester) async {
      final capture = FakeCaptureGateway();
      final system = FakeProductSystemGateway(
        microphonePermission: ProductPermissionStatus.denied,
      );
      await tester.pumpWidget(
        productTestApp(FakeSessionRepository(), capture, system: system),
      );
      await tester.pumpAndSettle();
      final record = find.byKey(const Key('product-primary-action'));
      await tester.tap(record);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.viewPermissions));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('privacy-permissions-page')), findsOneWidget);
      expect(system.openSettingsCount, 0);
      await tapPrivacyAction(tester, 'privacy-system-settings');
      expect(system.openSettingsCount, 1);
      system.microphonePermission = ProductPermissionStatus.authorized;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('product-microphone-permission')),
          matching: find.text(l10n.allowed),
        ),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(record.hitTestable(), findsOneWidget);
      expect(capture.startTitles, isEmpty);
      await tester.tap(record);
      await tester.pumpAndSettle();
      expect(capture.startTitles, hasLength(1));
      expect(system.requestedPermissions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('privacy retry reads device state without requesting access', (
    tester,
  ) async {
    final system = FakeProductSystemGateway()
      ..overviewError = StateError('offline');
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        system: system,
      ),
    );
    await tester.pumpAndSettle();
    await openSettingsItem(tester, 'settings-privacy');
    system.overviewError = null;
    system.cameraPermission = ProductPermissionStatus.unavailable;
    await tapPrivacyAction(tester, 'privacy-retry');
    expect(find.byKey(const Key('privacy-retry')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('product-camera-permission')),
        matching: find.text(l10n.unavailable),
      ),
      findsOneWidget,
    );
    expect(system.requestedPermissions, isEmpty);
    expect(system.openSettingsCount, 0);
  });

  testWidgets('privacy remains usable when system settings fail to open', (
    tester,
  ) async {
    final system = FakeProductSystemGateway(
      cameraPermission: ProductPermissionStatus.denied,
    )..openSettingsError = StateError('unavailable');
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        system: system,
      ),
    );
    await tester.pumpAndSettle();
    await openSettingsItem(tester, 'settings-privacy');
    await tapPrivacyAction(tester, 'privacy-system-settings');
    expect(find.text(l10n.couldNotOpenSystemSettingsTryAgain), findsOneWidget);
    expect(find.byKey(const Key('privacy-permissions-page')), findsOneWidget);
    system.openSettingsError = null;
    await tapPrivacyAction(tester, 'privacy-system-settings');
    expect(system.openSettingsCount, 2);
    expect(system.requestedPermissions, isEmpty);
  });

  testWidgets(
    'permission read failure ends loading and can recover on resume',
    (tester) async {
      final system = FakeProductSystemGateway()
        ..overviewError = StateError('native unavailable');
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          system: system,
        ),
      );
      await tester.pumpAndSettle();
      await openSettingsItem(tester, 'settings-privacy');
      expect(find.text('读取失败'), findsNWidgets(2));
      expect(find.text('正在读取系统状态'), findsNothing);
      system.overviewError = null;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('已允许'), findsNWidgets(2));
      expect(find.text('读取失败'), findsNothing);
    },
  );

  testWidgets(
    'Android requests only the selected permission and refreshes the result',
    (tester) async {
      final system = FakeProductSystemGateway(
        microphonePermission: ProductPermissionStatus.notGranted,
        cameraPermission: ProductPermissionStatus.notGranted,
      );
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          system: system,
        ),
      );
      await tester.pumpAndSettle();
      await openSettingsItem(tester, 'settings-privacy');
      expect(find.text('授权'), findsNWidgets(2));
      expect(system.requestedPermissions, isEmpty);
      expect(system.openSettingsCount, 0);
      await tester.tap(find.byKey(const Key('product-microphone-permission')));
      await tester.pumpAndSettle();
      expect(system.openSettingsCount, 0);
      expect(system.requestedPermissions, [ProductPermission.microphone]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      system.microphonePermission = ProductPermissionStatus.authorized;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('已允许'), findsOneWidget);
      expect(find.text('授权'), findsOneWidget);
    },
  );

  testWidgets(
    'permission request prevents duplicate prompts and handles denial',
    (tester) async {
      final completion = Completer<void>();
      final system =
          FakeProductSystemGateway(
              microphonePermission: ProductPermissionStatus.notGranted,
              cameraPermission: ProductPermissionStatus.notGranted,
            )
            ..requestOutcome = ProductPermissionStatus.denied
            ..requestCompletion = completion.future;
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          system: system,
        ),
      );
      await tester.pumpAndSettle();
      await openSettingsItem(tester, 'settings-privacy');
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('product-camera-permission'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-camera-permission')));
      await tester.pump();
      expect(find.text(l10n.waitingForPermission), findsOneWidget);
      await tester.tap(find.byKey(const Key('product-microphone-permission')));
      expect(system.requestedPermissions, [ProductPermission.camera]);
      completion.complete();
      await tester.pumpAndSettle();
      expect(find.text(l10n.denied), findsOneWidget);
      expect(find.text(l10n.allowAccess), findsOneWidget);
      await tapPrivacyAction(tester, 'privacy-system-settings');
      expect(system.openSettingsCount, 1);
      expect(system.requestedPermissions, [ProductPermission.camera]);
    },
  );

  testWidgets('permission request cancellation allows a later retry', (
    tester,
  ) async {
    final system = FakeProductSystemGateway(
      microphonePermission: ProductPermissionStatus.notGranted,
    )..requestCompletion = Future<void>.value();
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        system: system,
      ),
    );
    await tester.pumpAndSettle();
    await openSettingsItem(tester, 'settings-privacy');
    final completion = Completer<void>();
    system.requestCompletion = completion.future;
    await tester.tap(find.byKey(const Key('product-microphone-permission')));
    await tester.pump();
    completion.completeError(PlatformException(code: 'permission_cancelled'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法申请权限，请稍后重试。'), findsOneWidget);
    expect(find.text('等待授权'), findsNothing);
    system.requestCompletion = null;
    await tester.tap(find.byKey(const Key('product-microphone-permission')));
    await tester.pumpAndSettle();
    expect(system.requestedPermissions.length, 2);
    expect(find.text('授权'), findsNothing);
  });

  testWidgets('shows real permissions and opens iOS settings when denied', (
    tester,
  ) async {
    final system = FakeProductSystemGateway(
      microphonePermission: ProductPermissionStatus.denied,
      cameraPermission: ProductPermissionStatus.restricted,
    );
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        system: system,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('product-model-version')).hitTestable(),
      220,
    );
    expect(find.text('普通话 · 均衡'), findsOneWidget);
    await tester.tap(find.byKey(const Key('product-model-version')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('local-models-page')), findsOneWidget);
    expect(
      find.text(l10n.modelCenterIsNotConnectedRecordingsAnd),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await openSettingsItem(tester, 'settings-privacy');
    expect(find.text(l10n.denied), findsOneWidget);
    expect(find.text(l10n.restrictedByDevice), findsOneWidget);
    await tapPrivacyAction(tester, 'privacy-system-settings');
    expect(system.openSettingsCount, 1);
  });
}

class _MemoryAppearance extends AppearancePreference {
  @override
  ThemeMode mode = ThemeMode.system;
  @override
  Future<void> select(ThemeMode value) async {
    mode = value;
    notifyListeners();
  }
}

Future<void> _tapStorage(WidgetTester tester, String key) async {
  final item = find.byKey(ValueKey(key));
  if (item.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
  }
  await tester.tap(item);
  await tester.pumpAndSettle();
}

class _StorageTestRepository extends FakeSessionRepository {
  _StorageTestRepository()
    : super(
        initialItems: [
          for (final (index, sample) in _samples.indexed)
            SessionSummary.fromMap({
              'sessionId': 'r${index + 1}',
              'directory': '/memory/r${index + 1}',
              'state': 'completed',
              'title': sample.$1,
              'startedAtWall': DateTime.utc(
                2026,
                11,
                27 - index,
              ).toIso8601String(),
              'durationMs': sample.$2 * 1000,
              'durationSamples': sample.$2 * 16000,
              'isAudioImport': sample.$3,
              'hasTranscriptionGaps': index == 0,
            }),
        ],
      );

  // Vary duration and attachment counts to exercise the storage breakdown.
  static const _samples = [
    ('周五产品访谈', 136, false, 4),
    ('用户访谈 · 第二轮', 1122, true, 23),
    ('通勤时的一个想法', 90, false, 2),
    ('英语练习', 312, false, 7),
    ('项目周会', 1925, true, 38),
  ];
  String? failId;
  bool lowSpace = false;
  bool failStorage = false;

  @override
  Future<void> deleteSession(String sessionId) async {
    if (sessionId == failId) throw StateError('fixture delete failed');
    await super.deleteSession(sessionId);
  }

  @override
  Future<StorageOverview> storageOverview() async {
    if (failStorage) throw StateError('fixture storage read failed');
    const mb = 1024 * 1024;
    final used =
        212 +
        items.fold<int>(
          0,
          (sum, s) =>
              sum + _samples[int.parse(s.sessionId.substring(1)) - 1].$4,
        );
    return StorageOverview(
      appUsedBytes: used * mb,
      availableBytes: lowSpace
          ? 36 * mb
          : (18.4 * 1024 * mb).round() + (286 - used) * mb,
      totalBytes: 128 * 1024 * mb,
      minimumRequiredBytes: 512 * mb,
      canStartRecording: !lowSpace,
      sessionCount: items.length,
    );
  }
}
