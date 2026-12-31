import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/models/local_model_manager.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/domain/session/recovery.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/poc/poc_bridge.dart' show NativePoCBridge;
import 'package:momentai/product/app_coordinator.dart';
import 'package:momentai/product/pages/local_models_page.dart';
import 'package:momentai/product/product_theme.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/models.dart';
import 'support/product/sessions.dart';

void main() {
  final bailianOutput = Platform.environment['MOMENT_BAILIAN_LIVE_OUTPUT'];
  final missingModelOutput =
      Platform.environment['MOMENT_MISSING_REALTIME_OUTPUT'];
  if (bailianOutput != null || missingModelOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  testWidgets(
    'English home settings and models remain usable at 390pt and 2x text',
    (tester) async {
      setApplicationLanguage('en');
      addTearDown(() => setApplicationLanguage('zh'));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final modelRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('momentai-l10n-models-'),
      ))!;
      addTearDown(
        () => tester.runAsync(() => modelRoot.delete(recursive: true)),
      );
      final models = modelCenterForWidget(modelRoot);
      await tester.runAsync(models.initialize);
      await tester.runAsync(models.dismissRefinementSuggestion);
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          localModelManager: models,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final model = find.byKey(const Key('product-model-version'));
      await tester.scrollUntilVisible(model, 250);
      await tester.ensureVisible(model);
      await tester.pumpAndSettle();
      expect(model.hitTestable(), findsOneWidget);
      await tester.tap(model);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(LocalTranscriptionModelsPage), findsOneWidget);
      expect(find.textContaining('Mandarin'), findsWidgets);
    },
  );

  for (final width in [390, 320]) {
    testWidgets(
      'missing realtime model offers cancel, one recording, and download at ${width}px',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final manager = MissingRealtimeModel();
        addTearDown(manager.dispose);
        final capture = FakeCaptureGateway();
        final system = FakeProductSystemGateway();
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(
                activeSessionTranscriptCount: 0,
                initialItems: [
                  sessionSummary(
                    id: 'r1',
                    title: '周五产品访谈',
                    startedAt: DateTime(2026, 11, 27),
                    durationMs: 136000,
                    imageCount: 2,
                    bookmarkCount: 1,
                  ),
                  sessionSummary(
                    id: 'r2',
                    title: '用户访谈 · 第二轮',
                    startedAt: DateTime(2026, 11, 26),
                    durationMs: 1122000,
                    originalAudioName: '访谈.m4a',
                  ),
                ],
              ),
              capture,
              system: system,
              experience: FakeSessionExperienceGateway(
                timeline: capture.timelineItems,
                playbackDurationMs: 2000,
              ),
              localModelManager: manager,
              theme: missingModelOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> press(String key) async {
          final control = find.byKey(Key(key));
          await tester.ensureVisible(control);
          await tester.tap(control);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        Future<void> frame(String name) async {
          if (missingModelOutput != null) {
            await saveAcceptanceFrame(tester, missingModelOutput, width, name);
          }
        }

        await press('home-record');
        expect(find.byKey(const Key('record-model-missing')), findsOneWidget);
        expect(find.text(l10n.recordModelNeeded), findsOneWidget);
        expect(capture.startTitles, isEmpty);
        expect(system.requestedPermissions, isEmpty);
        await frame('missing');
        await press('record-model-cancel');
        expect(capture.startTitles, isEmpty);
        await press('home-record');
        await press('record-model-audio-only');
        expect(capture.startedWithCloud, isFalse);
        expect(capture.current.recordingOnly, isTrue);
        expect(
          manager.snapshot.activeRealtimeModelId,
          bilingualRealtimeModelId,
        );
        expect(manager.downloads, 0);
        expect(find.text(l10n.recordOnlyState), findsOneWidget);
        await frame('record-only');
        await press('toggle-product-recording-pause');
        expect(capture.current.recordingOnly, isTrue);
        await press('product-capture-bookmark');
        await press('toggle-product-recording-pause');
        await press('end-product-recording');
        await press('confirm-end-product-recording');
        expect(capture.bookmarkCount, 1);
        expect(capture.stopCount, 1);
        expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
        await press('detail-fulltext-tab');
        final transcribe = find.byKey(const Key('fulltext-refine-action'));
        expect(tester.widget<TextButton>(transcribe).onPressed, isNotNull);
        expect(
          find.descendant(
            of: transcribe,
            matching: find.text(l10n.transcribeRecording),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(transcribe);
        await tester.pumpAndSettle();
        expect(transcribe.hitTestable(), findsOneWidget);
        await press('fulltext-refine-action');
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(l10n.localPostTranscription),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text(l10n.cancel).last);
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await press('home-record');
        expect(find.byKey(const Key('record-model-missing')), findsOneWidget);
        await tester.tap(find.byKey(const Key('record-model-download')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(manager.downloads, 1);
        expect(capture.startTitles, hasLength(1));
        expect(find.byKey(const Key('record-model-audio-only')), findsNothing);
        await frame('downloading');
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          closeTo(.4, .001),
        );
        manager.failDownload();
        await tester.pumpAndSettle();
        expect(capture.startTitles, hasLength(1));
        expect(find.text('连接中断'), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const Key('record-model-download')),
        );
        await tester.tap(find.byKey(const Key('record-model-download')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(manager.downloads, 2);
        manager.finishDownload();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('record-model-start')), findsOneWidget);
        expect(capture.startTitles, hasLength(1));
        await frame('ready');
        await press('record-model-start');
        expect(capture.startTitles, hasLength(2));
        expect(capture.startedWithCloud, isFalse);
        expect(capture.current.recordingOnly, isFalse);
        expect(
          manager.snapshot.activeRealtimeModelId,
          bilingualRealtimeModelId,
        );
        await tester.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('closing a pending model download cannot start a recording', (
    tester,
  ) async {
    final models = MissingRealtimeModel();
    addTearDown(models.dispose);
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        capture,
        localModelManager: models,
      ),
    );
    await tester.pumpAndSettle();
    await startProductCapture(tester);
    await tester.tap(find.byKey(const Key('record-model-download')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(models.hasOperation, isTrue);
    await tester.tap(find.byKey(const Key('record-model-cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('record-model-missing')), findsNothing);
    models.finishDownload();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(capture.startTitles, isEmpty);
    await startProductCapture(tester);
    expect(capture.startTitles, hasLength(1));
    expect(capture.current.recordingOnly, isFalse);
  });

  for (final width in [402, 320]) {
    testWidgets(
      'model center separates the on-device default from Bailian at $width',
      (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        final speech = BailianSettings();
        await speech.save(
          useCloud: true,
          updated: BailianConnection(
            Uri.parse(defaultBailianEndpoint),
            'fixture-only',
          ),
        );
        final target = speech.connection!;
        await speech.rememberRecordingConsent(target);
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('momentai-model-default-'),
        ))!;
        addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
        final models = modelCenterForWidget(root)
          ..attachRuntimeSwitcher(WidgetModelSwitcher());
        addTearDown(models.dispose);
        await tester.runAsync(() => models.download(balancedRealtimeModelId));
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 874,
        );
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final theme = buildProductTheme(
          brightness: width == 320 ? Brightness.dark : Brightness.light,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(),
              FakeCaptureGateway(),
              bailian: BailianRecording(NativePoCBridge(), speech),
              localModelManager: models,
              theme: bailianOutput == null ? theme : acceptanceTheme(theme),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await openSettingsItem(tester, 'product-model-version');
        Finder inModel(String id, String label) => find.descendant(
          of: find.byKey(Key('local-model-$id')),
          matching: find.text(label),
        );
        expect(find.text(l10n.localModelsCloudHint), findsOneWidget);
        expect(inModel(lightweightRealtimeModelId, '本机默认'), findsOneWidget);
        expect(inModel(balancedRealtimeModelId, '已安装'), findsOneWidget);
        expect(find.text(l10n.inUse), findsNothing);
        if (bailianOutput != null) {
          await saveAcceptanceFrame(
            tester,
            bailianOutput,
            width,
            'cloud-default',
          );
        }

        final setDefault = inModel(balancedRealtimeModelId, '设为本机默认');
        await tester.ensureVisible(setDefault);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(setDefault);
          for (
            var i = 0;
            i < 100 &&
                models.snapshot.activeRealtimeModelId !=
                    balancedRealtimeModelId;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });
        await tester.pumpAndSettle();
        expect(inModel(balancedRealtimeModelId, '本机默认'), findsOneWidget);
        expect(find.text(l10n.inUse), findsNothing);
        expect(speech.enabled, isTrue);
        expect(target.matches(speech.connection), isTrue);
        expect(speech.hasRememberedConsent, isTrue);

        // A saved connection by itself must not hide the active on-device model.
        await speech.save(useCloud: false);
        await tester.pumpAndSettle();
        expect(target.matches(speech.connection), isTrue);
        expect(inModel(balancedRealtimeModelId, '本机默认'), findsOneWidget);
        expect(find.text(l10n.inUse), findsNothing);
        expect(find.text(l10n.localModelsCloudHint), findsNothing);
        if (bailianOutput != null) {
          await saveAcceptanceFrame(
            tester,
            bailianOutput,
            width,
            'local-default',
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'model center downloads, installs and safely switches realtime model',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final modelRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('momentai-model-widget-'),
      ))!;
      addTearDown(
        () => tester.runAsync(() => modelRoot.delete(recursive: true)),
      );
      final switcher = WidgetModelSwitcher();
      final models = modelCenterForWidget(modelRoot)
        ..attachRuntimeSwitcher(switcher);
      await tester.runAsync(models.initialize);
      await tester.runAsync(models.dismissRefinementSuggestion);
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          localModelManager: models,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('设置').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.scrollUntilVisible(
        find.byKey(const Key('product-model-version')),
        220,
      );
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('product-model-version'))),
        alignment: .5,
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('product-model-version')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final refinementCard = find.byKey(
        const Key('local-model-$senseVoiceRefinementModelId'),
      );
      await tester.scrollUntilVisible(refinementCard, 220);
      expect(find.text(l10n.postAsrGroup), findsOneWidget);
      expect(find.text(l10n.multilingualRefinement), findsOneWidget);
      expect(find.textContaining('SenseVoice Small · 本地运行'), findsNothing);
      await tester.ensureVisible(find.text(l10n.multilingualRefinement));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.multilingualRefinement));
      await tester.pumpAndSettle();
      expect(find.textContaining('SenseVoice Small · 本地运行'), findsOneWidget);
      final balancedButton = find.byKey(
        const Key('primary-model-$balancedRealtimeModelId'),
      );
      await tester.scrollUntilVisible(balancedButton, 260);
      await tester.ensureVisible(balancedButton);
      await tester.pump();
      await tester.tap(balancedButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('下载后将校验'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() => models.download(balancedRealtimeModelId));
      await tester.pump();
      expect(tester.widget<TextButton>(balancedButton).onPressed, isNotNull);
      expect(find.text('设为本机默认'), findsOneWidget);

      expect(find.byKey(const Key('switch-realtime-model')), findsNothing);
      await tester.runAsync(() async {
        await tester.tap(balancedButton);
        for (
          var i = 0;
          i < 100 &&
              models.snapshot.activeRealtimeModelId != balancedRealtimeModelId;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.fling(
        find.byKey(const Key('local-models-page')),
        const Offset(0, 1200),
        2000,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.descendant(
          of: find.byKey(const Key('local-model-$balancedRealtimeModelId')),
          matching: find.text(l10n.onDeviceDefault),
        ),
        findsOneWidget,
      );
      expect(
        models.snapshot.stateFor(balancedRealtimeModelId)?.phase,
        LocalModelInstallPhase.active,
      );

      final balancedActions = find.byKey(
        const Key('model-actions-$balancedRealtimeModelId'),
      );
      await tester.scrollUntilVisible(balancedActions.hitTestable(), 220);
      await tester.tap(balancedActions);
      await tester.pumpAndSettle();
      expect(find.textContaining('请先更换本机默认模型'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      final lightweightButton = find.byKey(
        const Key('primary-model-$lightweightRealtimeModelId'),
      );
      await tester.scrollUntilVisible(lightweightButton, -260);
      await tester.ensureVisible(lightweightButton);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(lightweightButton);
        for (
          var i = 0;
          i < 100 &&
              models.snapshot.activeRealtimeModelId !=
                  lightweightRealtimeModelId;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();
      expect(switcher.modelIds, contains(lightweightRealtimeModelId));
      expect(models.snapshot.activeRealtimeModelId, lightweightRealtimeModelId);

      await tester.scrollUntilVisible(balancedActions, 240);
      await tester.ensureVisible(balancedActions);
      await tester.pumpAndSettle();
      await tester.tap(balancedActions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除模型'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('confirm-model-remove-$balancedRealtimeModelId')),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => models.remove(balancedRealtimeModelId));
      await tester.pumpAndSettle();
      expect(
        models.snapshot.stateFor(balancedRealtimeModelId)?.phase,
        LocalModelInstallPhase.unavailable,
      );
    },
  );

  testWidgets(
    'model center reports missing files for the selected model after restart',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('momentai-selected-files-'),
      ))!;
      addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
      final initial = modelCenterForWidget(root)
        ..attachRuntimeSwitcher(WidgetModelSwitcher());
      final restored = modelCenterForWidget(root);
      addTearDown(initial.dispose);
      addTearDown(restored.dispose);
      await tester.runAsync(() async {
        await initial.download(balancedRealtimeModelId);
        await initial.activateRealtime(balancedRealtimeModelId);
        await Directory(
          '${root.path}/installed/$balancedRealtimeModelId',
        ).delete(recursive: true);
        await restored.initialize();
      });
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          localModelManager: restored,
        ),
      );
      await tester.pumpAndSettle();
      await openSettingsItem(tester, 'product-model-version');
      final selected = find.byKey(const Key('current-local-model'));
      expect(
        find.descendant(of: selected, matching: find.text('本机默认模型：普通话 · 均衡')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: selected,
          matching: find.text(l10n.localModelFilesUnavailable),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: selected,
          matching: find.text(l10n.localModelVerifiedOffline),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'an unfinished optional refinement download does not block recording',
    (tester) async {
      final modelRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('momentai-model-suggestion-'),
      ))!;
      addTearDown(
        () => tester.runAsync(() => modelRoot.delete(recursive: true)),
      );
      final models = modelCenterForWidget(modelRoot)
        ..attachRuntimeSwitcher(WidgetModelSwitcher());
      final partial = File(
        '${modelRoot.path}/downloads/'
        '$senseVoiceRefinementModelId-test-v1.tar.bz2.part',
      );
      await tester.runAsync(() async {
        await partial.parent.create(recursive: true);
        await partial.writeAsBytes(const [9, 8], flush: true);
      });
      await tester.runAsync(models.initialize);
      final capture = FakeCaptureGateway();
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          capture,
          localModelManager: models,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(models.snapshot.initialized, isTrue);
      expect(models.snapshot.shouldSuggestRefinementDownload, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.byKey(const Key('home-record')));
      // File reads complete on the host event loop. Deliver their callbacks
      // and the resulting UI microtasks until the actual recorder starts.
      for (
        var attempt = 0;
        attempt < 100 && capture.startTitles.isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('product-capture-duration')), findsOneWidget);
      expect(capture.startTitles, hasLength(1));
      expect(capture.current.recordingOnly, isFalse);
      expect(await tester.runAsync(partial.exists), isTrue);
    },
  );

  test('model operations block new recording and recovery mutation', () async {
    final capture = FakeCaptureGateway();
    final coordinator = AppCoordinator(
      captureGateway: capture,
      sessionRepository: FakeSessionRepository(),
      systemGateway: FakeProductSystemGateway(),
      modelOperationActive: () => true,
    );
    addTearDown(coordinator.dispose);

    await expectLater(
      coordinator.startRecording('不应开始'),
      throwsA(isA<StateError>()),
    );
    expect(capture.startTitles, isEmpty);
    await expectLater(
      coordinator.recoverSession(
        const RecoveryCandidate(
          sessionId: 'blocked',
          directory: '/tmp/blocked',
          state: 'recording',
          committedMs: 0,
          rpoMs: 0,
          rpoPass: true,
        ),
      ),
      throwsA(isA<StateError>()),
    );
    expect(capture.recoverCount, 0);
  });
}
