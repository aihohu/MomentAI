import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/core/session/recording_ports.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/poc/poc_bridge.dart' show NativePoCBridge;
import 'package:momentai/product/product_theme.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/models.dart';
import 'support/product/sessions.dart';

void main() {
  final bailianOutput = Platform.environment['MOMENT_BAILIAN_LIVE_OUTPUT'];
  final gapOutput = Platform.environment['MOMENT_GAP_ACCEPTANCE_OUTPUT'];
  if (bailianOutput != null || gapOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  for (final width in [402, 390, 320]) {
    testWidgets(
      'long recording keeps cloud controls and per-record reading position at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320
              ? 640
              : width == 402
              ? 874
              : 844,
        );
        tester.view.devicePixelRatio = 1;
        if (width == 402) {
          const insets = FakeViewPadding(top: 62, bottom: 34);
          tester.view.padding = insets;
          tester.view.viewPadding = insets;
        }
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final capture = _CloudControlCapture()
          ..timelineItems.addAll(List.generate(100, captureTranscript));
        final settings = BailianSettings()
          ..enabled = true
          ..connection = BailianConnection(
            Uri.parse(defaultBailianEndpoint),
            'synthetic',
          );
        final bridge = _CloudControlBridge(capture);
        final live = BailianRecording(
          bridge,
          settings,
          localModelReady: () => true,
          localWorkerActive: (_) => capture.current.localFromSample != null,
          connect: (_) async => throw const SocketException('offline'),
          retryDelay: const Duration(minutes: 1),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(),
              capture,
              bailian: live,
              theme: gapOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await startProductCapture(tester);
        if (width == 402) {
          final agree = find.widgetWithText(
            FilledButton,
            l10n.recordConfirmCloudStart,
          );
          final local = find.widgetWithText(TextButton, l10n.localRecordOption);
          expect(agree.hitTestable(), findsOneWidget);
          expect(local.hitTestable(), findsOneWidget);
          expect(tester.getRect(agree).top, greaterThanOrEqualTo(62));
          expect(tester.getRect(local).bottom, lessThanOrEqualTo(840));
        }

        await tester.ensureVisible(
          find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
        );
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
        );
        await tester.pumpAndSettle();
        final stop = find.byKey(const Key('capture-stop-cloud'));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(stop.hitTestable(), findsOneWidget);
        expect(
          find.byKey(const Key('capture-switch-local')).hitTestable(),
          findsOneWidget,
        );
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'long');
        }
        expect(
          find.byKey(const ValueKey('product-timeline-capture_transcript_99')),
          findsOneWidget,
        );
        final captureList = find.byKey(const Key('product-capture-page'));
        final position = tester
            .state<ScrollableState>(
              find.descendant(
                of: captureList,
                matching: find.byType(Scrollable),
              ),
            )
            .position;
        if (width == 320) {
          expect(find.text(l10n.captureEndShort), findsOneWidget);
          expect(
            tester.widget<Text>(find.text(l10n.captureEndShort)).semanticsLabel,
            l10n.captureEndLabel,
          );
        }
        await tester.drag(captureList, const Offset(0, 330));
        await tester.pumpAndSettle();
        final beforeRouteChange = position.pixels;
        expect(beforeRouteChange, greaterThan(0));
        await tester.tap(stop);
        await tester.pumpAndSettle();
        expect(capture.current.state, 'recording');
        expect(find.text(l10n.speechCloudStopped), findsOneWidget);
        final local = find.byKey(const Key('capture-switch-local'));
        expect(position.pixels, closeTo(beforeRouteChange, 1));
        expect(local.hitTestable(), findsOneWidget);
        await tester.tap(local);
        await tester.pumpAndSettle();
        expect(capture.current.state, 'recording');
        expect(find.text(l10n.speechLocalAfterCloud), findsOneWidget);
        expect(position.pixels, closeTo(beforeRouteChange, 1));
        expect(bridge.calls, [false, true]);
        expect(settings.enabled, isTrue);
        expect(capture.stopCount, 0);
        await tester.pumpWidget(const SizedBox());
        live.dispose();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final width in [402, 390, 320]) {
    testWidgets(
      'cloud recording controls keep audio running at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320
              ? 640
              : width == 402
              ? 874
              : 844,
        );
        tester.view.devicePixelRatio = 1;
        if (width == 402) {
          const insets = FakeViewPadding(top: 62, bottom: 34);
          tester.view.padding = insets;
          tester.view.viewPadding = insets;
        }
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final capture = _CloudControlCapture();
        final settings = BailianSettings()
          ..enabled = true
          ..connection = BailianConnection(
            Uri.parse(defaultBailianEndpoint),
            'synthetic',
          );
        final bridge = _CloudControlBridge(capture);
        final live = BailianRecording(
          bridge,
          settings,
          localModelReady: () => true,
          localWorkerActive: (_) => capture.current.localFromSample != null,
          connect: (_) async => throw const SocketException('offline'),
          retryDelay: const Duration(minutes: 1),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(),
              capture,
              bailian: live,
              theme: gapOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await startProductCapture(tester);
        if (width == 402) {
          final agree = find.widgetWithText(
            FilledButton,
            l10n.recordConfirmCloudStart,
          );
          final local = find.widgetWithText(TextButton, l10n.localRecordOption);
          expect(agree.hitTestable(), findsOneWidget);
          expect(local.hitTestable(), findsOneWidget);
          expect(tester.getRect(agree).top, greaterThanOrEqualTo(62));
          expect(tester.getRect(local).bottom, lessThanOrEqualTo(840));
        }
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'consent');
        }
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
        );
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
        );
        await tester.pumpAndSettle();
        final stop = find.byKey(const Key('capture-stop-cloud'));
        await tester.ensureVisible(stop);
        await tester.pumpAndSettle();
        expect(stop.hitTestable(), findsOneWidget);
        if (gapOutput != null) {
          await saveAcceptanceFrame(
            tester,
            gapOutput,
            width,
            'recording-offline',
          );
        }
        await tester.tap(stop);
        await tester.pumpAndSettle();
        expect(capture.current.state, 'recording');
        expect(find.text(l10n.speechCloudStopped), findsOneWidget);
        final local = find.byKey(const Key('capture-switch-local'));
        await tester.ensureVisible(local);
        await tester.pumpAndSettle();
        await tester.tap(local);
        await tester.pumpAndSettle();
        expect(capture.current.state, 'recording');
        expect(find.text(l10n.speechLocalAfterCloud), findsOneWidget);
        expect(bridge.calls, [false, true]);
        expect(settings.enabled, isTrue);
        expect(capture.stopCount, 0);
        if (gapOutput != null) {
          await saveAcceptanceFrame(
            tester,
            gapOutput,
            width,
            'recording-local',
          );
        }
        await tester.pumpWidget(const SizedBox());
        live.dispose();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final width in [390, 320]) {
    testWidgets(
      '$width missing model can use Bailian just once after confirming the target',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width.toDouble(), width == 320 ? 640 : 844);
        t.platformDispatcher.textScaleFactorTestValue = width == 320 ? 1.5 : 1;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final target = BailianConnection(
          bailianEndpoint('ws-review.cn-beijing.maas.aliyuncs.com')!,
          'fixture-only',
          modelId: bailianParaformerModel,
        );
        final settings = BailianSettings()..connection = target;
        final live = BailianRecording(NativePoCBridge(), settings);
        final models = MissingRealtimeModel();
        final capture = FakeCaptureGateway();
        final system = FakeProductSystemGateway();
        addTearDown(models.dispose);
        await t.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(
                initialItems: [
                  sessionSummary(
                    id: 'r1',
                    title: '周五产品访谈',
                    startedAt: DateTime(2026, 11, 27, 10),
                    durationMs: 136000,
                    imageCount: 2,
                    thoughtCount: 1,
                    hasTranscriptionGaps: true,
                    bookmarkCount: 1,
                  ),
                  sessionSummary(
                    id: 'r2',
                    title: '用户访谈 · 第二轮',
                    startedAt: DateTime(2026, 11, 26, 10),
                    durationMs: 1122000,
                    originalAudioName: '访谈.m4a',
                  ),
                ],
              ),
              capture,
              system: system,
              bailian: live,
              localModelManager: models,
              theme: bailianOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await t.pumpAndSettle();
        final once = find.byKey(const Key('record-model-bailian'));
        Future<void> hit(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
        }

        Future<void> frame(String name) async {
          if (bailianOutput != null) {
            await saveAcceptanceFrame(t, bailianOutput, width, name);
          }
        }

        await startProductCapture(t);
        await t.ensureVisible(once);
        await frame('missing');
        await hit(once);
        expect(find.text(bailianParaformerModel), findsOneWidget);
        expect(find.text('北京 · 业务空间 ws-review'), findsOneWidget);
        await frame('consent');
        await hit(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byTooltip(l10n.close),
          ),
        );
        expect(once, findsOneWidget);
        expect(capture.startTitles, isEmpty);
        expect(system.requestedPermissions, isEmpty);
        await hit(once);
        settings.connection = BailianConnection(target.endpoint, target.key);
        final start = find.widgetWithText(
          FilledButton,
          l10n.recordConfirmCloudStart,
        );
        await hit(start);
        expect(capture.startTitles, isEmpty);
        expect(system.requestedPermissions, isEmpty);
        expect(find.text(l10n.recordBailianTargetChanged), findsOneWidget);
        await t.pump(const Duration(seconds: 6));
        await t.pumpAndSettle();
        settings.connection = target;
        await startProductCapture(t);
        await hit(once);
        await hit(start);
        expect(capture.startedWithCloud, isTrue);
        expect(capture.current.recordingOnly, isFalse);
        expect(settings.enabled, isFalse);
        expect(models.snapshot.activeRealtimeModelId, bilingualRealtimeModelId);
      },
    );
  }

  testWidgets(
    'one recording can target a saved secondary workspace without changing the default',
    (t) async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      final first = BailianAccount(
        'one',
        '访谈',
        Uri.parse(defaultBailianEndpoint),
        'key-one',
        [const BailianSpeechModel('a', bailianModel, '会议')],
      );
      final second = BailianAccount(
        'two',
        '项目组',
        bailianEndpoint('ws-review.cn-beijing.maas.aliyuncs.com')!,
        'key-two',
        [const BailianSpeechModel('a', bailianParaformerModel, '会议')],
      );
      await settings.storeAccount(first);
      await settings.storeAccount(second);
      final modelManager = MissingRealtimeModel();
      addTearDown(modelManager.dispose);
      final capture = FakeCaptureGateway(), system = FakeProductSystemGateway();
      final live = BailianRecording(
        NativePoCBridge(),
        settings,
        connect: (config) async {
          expect(config.matches(second.target(second.models.first)), isTrue);
          throw const SocketException('offline fixture');
        },
      );
      await t.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          capture,
          system: system,
          bailian: live,
          localModelManager: modelManager,
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await startProductCapture(t);
      final once = find.byKey(const Key('record-model-bailian'));
      final pick = find.byKey(const Key('temporary-two-a'));
      await tap(once);
      await tap(pick);
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.text('项目组')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.text(bailianParaformerModel),
        ),
        findsOneWidget,
      );
      await tap(
        find.descendant(of: dialog, matching: find.byTooltip(l10n.close)),
      );
      expect(capture.startTitles, isEmpty);
      expect(system.requestedPermissions, isEmpty);
      await tap(once);
      await tap(pick);
      await tap(
        find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
      );
      expect(capture.startedWithCloud, isTrue);
      expect(settings.connection!.serviceId, first.id);
      expect(settings.enabled, isFalse);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'missing model opens unconfigured Bailian without starting the microphone',
    (t) async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      final live = BailianRecording(NativePoCBridge(), settings);
      final models = MissingRealtimeModel();
      final capture = FakeCaptureGateway();
      final system = FakeProductSystemGateway();
      addTearDown(models.dispose);
      await t.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          capture,
          system: system,
          bailian: live,
          localModelManager: models,
        ),
      );
      await t.pumpAndSettle();
      await startProductCapture(t);
      await t.tap(find.text(l10n.recordSetupBailian));
      await t.pumpAndSettle();
      expect(find.text(l10n.svcSpeechConnection), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byKey(const Key('record-model-missing')), findsOneWidget);
      await t.tap(find.text(l10n.recordSetupBailian));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextFormField).last, 'setup-fixture');
      final save = find.text(l10n.save);
      await t.ensureVisible(save);
      await t.tap(save);
      await t.pumpAndSettle();
      expect(settings.connection!.modelId, bailianModel);
      final once = find.text(l10n.recordModelBailianOnce);
      await t.ensureVisible(once);
      await t.tap(once);
      await t.pumpAndSettle();
      expect(find.text(l10n.confirmBailianRecording), findsOneWidget);
      await t.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byTooltip(l10n.close),
        ),
      );
      await t.pumpAndSettle();
      expect(capture.startTitles, isEmpty);
      expect(system.requestedPermissions, isEmpty);
      expect(settings.enabled, isFalse);
    },
  );

  testWidgets('cloud default requires confirmation for this recording', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final capture = FakeCaptureGateway();
    final settings = BailianSettings();
    await settings.save(
      useCloud: true,
      updated: BailianConnection(
        Uri.parse(defaultBailianEndpoint),
        'synthetic-key',
      ),
    );
    final live = BailianRecording(NativePoCBridge(), settings);
    final models = MissingRealtimeModel();
    addTearDown(models.dispose);
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        capture,
        bailian: live,
        localModelManager: models,
      ),
    );
    await tester.pumpAndSettle();
    await startProductCapture(tester);
    expect(find.text(l10n.confirmBailianRecording), findsOneWidget);
    await tester.tap(find.text(l10n.speechRememberConsent));
    await tester.tap(find.byTooltip(l10n.close));
    await tester.pumpAndSettle();
    expect(capture.startTitles, isEmpty);
    expect(settings.hasRememberedConsent, isFalse);
    await startProductCapture(tester);
    await tester.tap(find.text(l10n.speechRememberConsent));
    await tester.tap(find.text(l10n.localRecordOption));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('record-model-missing')), findsOneWidget);
    expect(models.checks, 1);
    expect(settings.hasRememberedConsent, isFalse);
    await tester.tap(find.byKey(const Key('record-model-cancel')));
    await tester.pumpAndSettle();
    await startProductCapture(tester);
    await tester.tap(find.text(l10n.speechRememberConsent));
    await tester.tap(
      find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
    );
    await tester.pumpAndSettle();
    expect(capture.startedWithCloud, isTrue);
    expect(models.checks, 1);
    expect(capture.current.recordingOnly, isFalse);
    expect(find.byKey(const Key('product-capture-page')), findsOneWidget);
    expect(settings.hasRememberedConsent, isTrue);
    await tester.pumpWidget(const SizedBox());
    final secondCapture = FakeCaptureGateway();
    final reloaded = BailianSettings();
    await reloaded.initialize();
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        secondCapture,
        bailian: BailianRecording(NativePoCBridge(), reloaded),
        localModelManager: models,
      ),
    );
    await tester.pumpAndSettle();
    await startProductCapture(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(secondCapture.startedWithCloud, isTrue);
  });
}

class _CloudControlCapture extends FakeCaptureGateway {
  @override
  Future<CaptureSnapshot> start({
    required String title,
    bool bailianRealtime = false,
    bool recordingOnly = false,
  }) async {
    await super.start(title: title, bailianRealtime: bailianRealtime);
    setRoute(null, null);
    return current;
  }

  void setRoute(int? stopped, int? local) {
    current = CaptureSnapshot.fromMap({
      'state': 'recording',
      'sessionId': 'session_active',
      'directory': '/tmp/session_active',
      'bailianRealtime': true,
      'cloudStoppedAtSample': stopped,
      'localFromSample': local,
      'capturedMs': 2840000,
      'committedMs': 2840000,
      'chunkCount': 2840,
      'asr': {'mode': 'normal'},
    });
    emit(current);
  }
}

class _CloudControlBridge extends Fake implements CloudRecordingPort {
  _CloudControlBridge(this.capture);
  final _CloudControlCapture capture;
  final calls = <bool>[];
  @override
  Future<List<TimelineItem>> timeline(String directory) async => [];
  @override
  Future<void> commitStage1Event(
    String directory, {
    required String type,
    required int sampleOffset,
    Map<String, Object?> payload = const {},
  }) async {}
  @override
  Future<void> stopCloudAudio(
    String sessionId, {
    required bool useLocal,
  }) async {
    expect(sessionId, 'session_active');
    calls.add(useLocal);
    capture.setRoute(45440000, useLocal ? 45440000 : null);
  }
}
