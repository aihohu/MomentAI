import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/asr/transcription_provider.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/core/session/recording_ports.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/poc/poc_bridge.dart' show NativePoCBridge;
import 'package:momentai/product/app_coordinator.dart';
import 'package:momentai/product/product_theme.dart';

import 'support/acceptance_render.dart';
import 'support/fake_bailian_socket.dart';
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
        )..attachFallback((_, _) async => false);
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
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(find.text(l10n.speechLocalUnavailable), findsOneWidget);
        expect(find.text(l10n.speechRetryLocal), findsOneWidget);
        expect(find.text(l10n.speechKeepLocal), findsNothing);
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

  for (final width in [402, 390, 320]) {
    testWidgets(
      'automatic on-device transcription can be kept for this recording at ${width}px',
      (t) async {
        final compact = width == 320;
        final rejected = width == 390;
        t.view.physicalSize = Size(width.toDouble(), compact ? 640 : 874);
        t.view.devicePixelRatio = 1;
        if (width == 402) {
          const insets = FakeViewPadding(top: 62, bottom: 34);
          t.view.padding = insets;
          t.view.viewPadding = insets;
        }
        t.platformDispatcher.textScaleFactorTestValue = compact ? 1.5 : 1;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final previous = applicationLocale;
        setApplicationLanguage(compact ? 'en' : 'zh');
        addTearDown(() => setApplicationLocale(previous));
        FlutterSecureStorage.setMockInitialValues({});
        final settings = BailianSettings();
        await settings.save(
          useCloud: true,
          updated: BailianConnection(
            Uri.parse(defaultBailianEndpoint),
            'fixture',
          ),
        );
        final capture = _CloudControlCapture()
          ..timelineItems.addAll(List.generate(10, captureTranscript));
        final bridge = _CloudControlBridge(capture);
        final live = _FallbackRecording(
          bridge,
          settings,
          extended: compact,
          rejected: rejected,
        )..attachFallback((_, _) async => true);
        final theme = buildProductTheme(
          brightness: compact ? Brightness.dark : Brightness.light,
        );
        await t.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(),
              capture,
              bailian: live,
              theme: gapOutput == null ? theme : acceptanceTheme(theme),
            ),
          ),
        );
        await t.pumpAndSettle();
        await startProductCapture(t);
        expect(find.text(l10n.speechCloudAutoScope), findsOneWidget);
        final agree = find.widgetWithText(
          FilledButton,
          l10n.recordConfirmCloudStart,
        );
        await t.ensureVisible(agree);
        await t.tap(agree);
        await t.pumpAndSettle();
        final page = find.byKey(const Key('product-capture-page'));
        final beforeFallback = t.getRect(page);
        await t.pump(const Duration(seconds: 4));
        await t.pumpAndSettle();
        expect(live.automaticLocal, isTrue);
        expect(t.getRect(page), beforeFallback);
        final status = rejected
            ? l10n.speechAutoLocalRejected
            : compact
            ? l10n.speechAutoLocalExtended
            : l10n.speechAutoLocal;
        expect(find.text(status), findsOneWidget);
        final stay = find.byKey(const Key('capture-stop-cloud'));
        expect(stay.hitTestable(), findsOneWidget);
        expect(find.text(l10n.speechKeepLocal), findsOneWidget);
        if (compact) {
          expect(find.text(l10n.captureHighlightShort), findsOneWidget);
        }
        expect(find.byKey(const Key('capture-switch-local')), findsNothing);
        if (gapOutput != null) {
          await saveAcceptanceFrame(t, gapOutput, width, 'fallback');
        }
        final session = capture.current.sessionId;
        final start = live.localWindows(session).last.start;
        const draft = '包装颜色先保留米白色';
        live.updateLocalPartial(
          TranscriptPartial(
            sessionId: session,
            startSample: start,
            endSample: start + 16000,
            text: draft,
          ),
        );
        await t.pumpAndSettle();
        expect(find.text(draft).hitTestable(), findsOneWidget);
        expect(find.text(l10n.captureLiveDraft), findsOneWidget);
        if (gapOutput != null) {
          await saveAcceptanceFrame(t, gapOutput, width, 'fallback-draft');
        }
        await t.tap(stay);
        await t.pumpAndSettle();
        await live.observe(capture.current);
        await t.pumpAndSettle();
        expect(find.text(draft), findsNothing);
        expect(bridge.calls, [true]);
        expect(live.isAuthorized(capture.current.sessionId), isFalse);
        expect(find.text(l10n.speechLocalAfterCloud), findsOneWidget);
        expect(capture.stopCount, 0);
        expect(settings.enabled, isTrue);
        expect(settings.autoFallback, isTrue);
        await t.pumpWidget(const SizedBox());
        live.dispose();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'a delayed read from a previous recording cannot replace the current timeline',
    (t) async {
      final capture = _DelayedCapture();
      final app = AppCoordinator(
        captureGateway: capture,
        sessionRepository: FakeSessionRepository(),
        systemGateway: FakeProductSystemGateway(),
      );
      addTearDown(app.dispose);
      await app.initialize();
      void switchSession(String id) {
        capture.current = CaptureSnapshot.fromMap({
          'state': 'recording',
          'sessionId': id,
          'directory': id,
        });
        capture.emit(capture.current);
      }

      switchSession('earlier');
      final read = app.refreshCaptureTimeline();
      await t.pump();
      switchSession('current');
      capture.earlier.complete([captureTranscript(12)]);
      await read;
      expect(app.captureTimeline, isEmpty);
      capture.timelineItems.addAll(List.generate(8, captureTranscript));
      await app.refreshCaptureTimeline();
      capture.timelineItems.removeLast();
      await app.refreshCaptureTimeline();
      expect(app.captureTimeline, hasLength(8));
      expect(app.timelineError, isNotNull);
      capture.timelineItems.addAll([
        captureTranscript(7),
        captureTranscript(8),
      ]);
      await app.refreshCaptureTimeline();
      expect(app.timelineError, isNull);
      expect(app.captureTimeline, hasLength(9));
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'a reconnect keeps the timeline fixed, hides queue diagnostics and retains history on read failure',
    (t) async {
      t.view.physicalSize = const Size(402, 874);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      final target = BailianConnection(
        Uri.parse(defaultBailianEndpoint),
        'fixture',
      );
      await settings.save(useCloud: true, updated: target);
      await settings.rememberRecordingConsent(target);
      final capture = _DelayedCapture()
        ..timelineItems.addAll(List.generate(40, captureTranscript));
      final pcm = StreamController<Map>.broadcast(sync: true);
      var offline = false;
      final socket = FakeBailianSocket();
      final live =
          BailianRecording(
              _CloudControlBridge(capture),
              settings,
              pcmEvents: pcm.stream,
              localModelReady: () => true,
              connect: (_) async {
                if (offline) throw const SocketException('offline');
                return socket.input.isClosed ? FakeBailianSocket() : socket;
              },
            )
            ..attachFallback((_, _) async => true)
            ..listen();
      await t.pumpWidget(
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
      await t.pumpAndSettle();
      await startProductCapture(t);
      final list = find.byKey(const Key('product-capture-page'));
      await t.drag(list, const Offset(0, 360));
      await t.pumpAndSettle();
      final row = t
          .widgetList<Text>(find.byType(Text).hitTestable())
          .firstWhere((w) => w.data?.contains('实时转写内容') == true)
          .data!;
      final top = t.getTopLeft(find.text(row)).dy;
      final bounds = t.getRect(list);
      if (gapOutput != null) {
        await saveAcceptanceFrame(t, gapOutput, 402, 'before-loss');
      }
      final cursor = capture.current.committedSamples;
      final id = capture.current.sessionId;
      pcm.add({
        'sessionId': id,
        'startSample': cursor,
        'pcm': Uint8List(32000),
      });
      offline = true;
      unawaited(socket.close());
      await t.pump();
      await live.observe(
        CaptureSnapshot.fromMap({
          'state': 'recording',
          'sessionId': id,
          'directory': capture.current.directory,
          'bailianRealtime': true,
          'lastCommittedSample': cursor + 16000,
        }),
      );
      capture.emit(capture.current);
      await t.pumpAndSettle();
      if (gapOutput != null) {
        await saveAcceptanceFrame(t, gapOutput, 402, 'reconnecting');
      }
      expect(t.getRect(list), bounds);
      expect(t.getTopLeft(find.text(row)).dy, closeTo(top, 1));
      capture.failRead = true;
      await t.pump(const Duration(seconds: 4));
      await t.pumpAndSettle();
      expect(live.automaticLocal, isTrue);
      expect(t.getTopLeft(find.text(row)).dy, closeTo(top, 1));
      capture.failRead = false;
      capture.timelineItems.addAll(
        List.generate(
          13,
          (i) => TimelineItem.fromMap({
            'kind': 'event',
            'type': 'asr_queue_overflow',
            'sampleOffset': cursor + i,
          }),
        ),
      );
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(t.getRect(list), bounds);
      expect(t.getTopLeft(find.text(row)).dy, closeTo(top, 1));
      if (gapOutput != null) {
        await saveAcceptanceFrame(t, gapOutput, 402, 'reading-on-device');
      }
      offline = false;
      await t.pump(const Duration(seconds: 55));
      await t.pumpAndSettle();
      expect(live.status, BailianStatus.live);
      expect(t.getRect(list), bounds);
      expect(t.getTopLeft(find.text(row)).dy, closeTo(top, 1));
      if (gapOutput != null) {
        await saveAcceptanceFrame(t, gapOutput, 402, 'reading-restored');
      }
      await t.tap(find.byKey(const Key('capture-jump-to-latest')));
      await t.pumpAndSettle();
      expect(find.text(l10n.systemEventRecorded), findsNothing);
      await t.pumpWidget(const SizedBox());
      live.dispose();
      await pcm.close();
    },
  );

  testWidgets(
    'local drafts follow the live tail, respect reading, and yield to finals or cloud',
    (t) async {
      t.view.physicalSize = const Size(402, 874);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      final target = BailianConnection(
        Uri.parse(defaultBailianEndpoint),
        'fixture',
      );
      await settings.save(useCloud: true, updated: target);
      await settings.rememberRecordingConsent(target);
      final capture = _CloudControlCapture()
        ..timelineItems.addAll(List.generate(40, captureTranscript));
      var online = false;
      final live = BailianRecording(
        _CloudControlBridge(capture),
        settings,
        connect: (_) async {
          if (!online) throw const SocketException('offline');
          return FakeBailianSocket();
        },
      )..attachFallback((_, _) async => true);
      addTearDown(live.dispose);
      await t.pumpWidget(
        productTestApp(FakeSessionRepository(), capture, bailian: live),
      );
      await t.pumpAndSettle();
      await startProductCapture(t);
      await t.pump(const Duration(seconds: 4));
      await t.pumpAndSettle();
      final session = capture.current.sessionId;
      final start = live.localWindows(session).last.start;
      final list = find.byKey(const Key('product-capture-page'));
      final position = t
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)),
          )
          .position;
      Future<void> draft(String text, {String? id, int offset = 0}) async {
        live.updateLocalPartial(
          TranscriptPartial(
            sessionId: id ?? session,
            startSample: start + offset,
            endSample: start + offset + 16000,
            text: text,
          ),
        );
        await t.pumpAndSettle();
      }

      final label = find.text(l10n.captureLiveDraft);
      await draft('different session', id: 'earlier');
      await draft('earlier window', offset: -16000);
      expect(label, findsNothing);
      await draft('first');
      expect(find.text('first').hitTestable(), findsOneWidget);
      final beforeGrowth = position.pixels;
      await draft('second line ' * 8);
      expect(find.text('first'), findsNothing);
      expect(label, findsOneWidget);
      expect(position.pixels, greaterThan(beforeGrowth));
      expect(position.extentAfter, lessThanOrEqualTo(1));
      await t.drag(list, const Offset(0, 340));
      await t.pumpAndSettle();
      final reading = position.pixels;
      await draft('still transcribing ' * 8);
      expect(position.pixels, closeTo(reading, 1));
      await t.tap(find.byKey(const Key('capture-jump-to-latest')));
      await t.pumpAndSettle();
      expect(position.extentAfter, lessThanOrEqualTo(1));
      expect(capture.timelineItems, hasLength(40));

      // The stored segment ID differs from the draft. Its sample position wins.
      capture.timelineItems.add(
        TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'offline-final',
          'sampleOffset': start,
          'endSample': start + 16000,
          'text': 'confirmed',
        }),
      );
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(label, findsNothing);
      expect(find.text('confirmed').hitTestable(), findsOneWidget);
      await draft('stale');
      expect(find.text('stale'), findsNothing);
      await draft('next segment', offset: 16000);
      expect(label, findsOneWidget);
      online = true;
      for (var i = 0; i < 55 && live.automaticLocal; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      await t.pumpAndSettle();
      expect(find.text(l10n.speechCloudLive), findsOneWidget);
      expect(find.text('next segment'), findsNothing);
      expect(label, findsNothing);
      expect(find.text('confirmed'), findsOneWidget);
      expect(capture.timelineItems, hasLength(41));
      await t.pumpWidget(const SizedBox());
    },
  );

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
    await openSettingsItem(tester, 'settings-default-live');
    final fallback = find.byKey(const Key('live-auto-fallback'));
    await tester.ensureVisible(fallback);
    await tester.pumpAndSettle();
    expect(fallback.hitTestable(), findsOneWidget);
    expect(
      find.descendant(
        of: fallback,
        matching: find.text(l10n.localModelFilesUnavailable),
      ),
      findsOneWidget,
    );
    expect(find.text(l10n.speechAutoFallbackHint), findsNothing);
    await tester.tap(fallback);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(NavigationDestination).first);
    await tester.pumpAndSettle();
    await startProductCapture(tester);
    expect(find.text(l10n.confirmBailianRecording), findsOneWidget);
    expect(find.text(l10n.speechCloudScope), findsOneWidget);
    expect(find.text(l10n.speechCloudAutoScope), findsNothing);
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

class _FallbackRecording extends BailianRecording {
  _FallbackRecording(
    _CloudControlBridge super.bridge,
    super.settings, {
    required this.extended,
    required bool rejected,
  }) : super(
         localModelReady: () => true,
         localWorkerActive: (_) =>
             bridge.capture.current.localFromSample != null,
         connect: (_) async {
           if (rejected) throw const WebSocketException('HTTP 403');
           throw const SocketException('offline');
         },
         retryDelay: const Duration(minutes: 1),
       );

  final bool extended;
  @override
  bool get fallbackExtended => extended;
}

class _DelayedCapture extends _CloudControlCapture {
  final earlier = Completer<List<TimelineItem>>();
  bool failRead = false;
  @override
  Future<List<TimelineItem>> timeline(String directory) async {
    if (directory == 'earlier') return earlier.future;
    if (failRead) throw StateError('busy');
    return super.timeline(directory);
  }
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
