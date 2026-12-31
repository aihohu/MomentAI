import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/l10n/language_controller.dart';
import 'package:momentai/product/app_coordinator.dart';
import 'package:momentai/product/appearance_preference.dart';
import 'package:momentai/product/product_theme.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

void main() {
  final styleOutput = Platform.environment['MOMENT_VISUAL_REVIEW_OUTPUT'];
  if (styleOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  for (final width in [402, 390, 320]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'compact capture controls stay in place at $width in ${brightness.name}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(
            width.toDouble(),
            width == 320
                ? 640
                : width == 402
                ? 874
                : 844,
          );
          tester.platformDispatcher.textScaleFactorTestValue = width == 320
              ? 1.5
              : 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final theme = buildProductTheme(
            brightness: brightness,
          ).copyWith(platform: TargetPlatform.iOS);
          final capture = FakeCaptureGateway()
            ..timelineItems.add(interviewTimeline().first);
          final app = productTestApp(
            FakeSessionRepository(
              initialItems: [
                sessionSummary(
                  id: 'interview',
                  title: '周五产品访谈',
                  thoughtCount: 1,
                  startedAt: DateTime(2026, 12, 12, 10, 30),
                  durationMs: 136000,
                ),
                sessionSummary(
                  id: 'audio-file',
                  title: '春季新品包装评审',
                  originalAudioName: '春季评审.m4a',
                  startedAt: DateTime(2026, 12, 12, 9, 30),
                  durationMs: 1938000,
                ),
                sessionSummary(
                  id: 'with-gap',
                  title: '和设计师聊品牌方向',
                  imageCount: 2,
                  thoughtCount: 1,
                  bookmarkCount: 1,
                  hasTranscriptionGaps: true,
                  startedAt: DateTime(2026, 12, 11, 16, 20),
                  durationMs: 1445000,
                ),
              ],
            ),
            capture,
            experience: FakeSessionExperienceGateway(
              playbackDurationMs: 136000,
              timeline: interviewTimeline(),
            ),
            theme: styleOutput == null ? theme : acceptanceTheme(theme),
            appearancePreference: AppearancePreference(),
          );
          final languages = LanguageController(
            store: MemoryLanguagePreferences(),
            systemLocale: () => const Locale('zh'),
            nativeSync: (_) async {},
          );
          addTearDown(languages.dispose);
          await tester.pumpWidget(
            LanguageScope(
              controller: languages,
              child: RepaintBoundary(key: acceptanceRenderBoundary, child: app),
            ),
          );
          await tester.pumpAndSettle();
          Future<void> frame(String name) async {
            expect(tester.takeException(), isNull);
            if (styleOutput != null) {
              await saveAcceptanceFrame(
                tester,
                styleOutput,
                width,
                '${brightness.name}-$name',
              );
            }
          }

          await frame('home');
          await tester.tap(find.byKey(const Key('product-session-interview')));
          await tester.pumpAndSettle();
          await frame('detail');
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('tab-ai')));
          await tester.pumpAndSettle();
          await frame('ai');
          await tester.tap(find.byType(NavigationDestination).at(2));
          await tester.pumpAndSettle();
          await frame('settings');
          await tester.tap(find.byKey(const Key('settings-appearance')));
          await tester.pumpAndSettle();
          await frame('appearance');
          await tester.tap(find.byKey(const ValueKey('appearance-system')));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(NavigationDestination).first);
          await tester.pumpAndSettle();
          if (width == 402) {
            const insets = FakeViewPadding(top: 62, bottom: 34);
            tester.view.padding = insets;
            tester.view.viewPadding = insets;
            addTearDown(tester.view.resetPadding);
            addTearDown(tester.view.resetViewPadding);
            await tester.pumpAndSettle();
          }
          await startProductCapture(tester);
          await tester.tap(find.byKey(const Key('product-capture-thought')));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('product-thought-input')),
            '优先验证首次配置体验。',
          );
          await tester.pumpAndSettle();
          final saveThought = find.byKey(const Key('save-product-thought'));
          await tester.ensureVisible(saveThought);
          await tester.tap(saveThought);
          await tester.pumpAndSettle();
          expect(capture.thoughts, ['优先验证首次配置体验。']);
          final timer = find.byKey(const Key('product-capture-duration'));
          final wave = find.byKey(const Key('capture-state-wave'));
          final clockRect = tester.getRect(timer);
          final waveRect = tester.getRect(wave);
          expect(waveRect.width, lessThanOrEqualTo(32));
          expect(waveRect.height, lessThanOrEqualTo(10));
          expect(waveRect.top, greaterThanOrEqualTo(clockRect.bottom));
          final finish = find.byKey(const Key('end-product-recording'));
          final pause = find.byKey(const Key('toggle-product-recording-pause'));
          final transportBounds = tester.getRect(pause);
          final endBounds = tester.getRect(finish);
          expect(
            find.descendant(
              of: pause,
              matching: find.text(l10n.capturePauseLabel),
            ),
            findsOneWidget,
          );
          expect(
            tester.getSize(finish).height,
            closeTo(tester.getSize(pause).height, 1),
          );
          if (width == 402) {
            final notes = tester.getRect(
              find.byKey(const Key('product-capture-thought')),
            );
            expect(endBounds.top - notes.bottom, inInclusiveRange(12, 16));
            expect(transportBounds.left, 32);
            expect(transportBounds.width, 104);
            expect(endBounds.left - transportBounds.right, 16);
            expect(endBounds.width, 218);
            expect(width - endBounds.right, 32);
            expect(clockRect.top, greaterThanOrEqualTo(62));
            expect(tester.getRect(finish).bottom, lessThanOrEqualTo(840));
            expect(tester.getRect(pause).bottom, lessThanOrEqualTo(840));
            await tester.pump(const Duration(seconds: 5));
            await tester.pumpAndSettle();
          }
          await frame('recording');
          await tester.tap(
            find.byKey(const Key('toggle-product-recording-pause')),
          );
          await tester.pumpAndSettle();
          expect(capture.current.state, 'paused');
          expect(
            find.descendant(
              of: pause,
              matching: find.text(l10n.captureResumeLabel),
            ),
            findsOneWidget,
          );
          expect(tester.getRect(pause), transportBounds);
          expect(tester.getRect(finish), endBounds);
          expect(tester.getRect(timer), clockRect);
          expect(tester.getRect(wave), waveRect);
          for (final action in ['photo', 'thought', 'bookmark']) {
            final button = find.byKey(ValueKey('product-capture-$action'));
            expect(button.hitTestable(), findsOneWidget);
            expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
          }
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
          await frame('paused');
          if (width == 402) {
            await tester.tap(finish);
            await tester.pumpAndSettle();
            expect(
              find
                  .byKey(const Key('confirm-end-product-recording'))
                  .hitTestable(),
              findsOneWidget,
            );
            await tester.tap(find.text(l10n.cancel));
            await tester.pumpAndSettle();
            expect(capture.current.state, 'paused');
          }
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets('capture actions remain reachable with large English labels', (
    tester,
  ) async {
    setApplicationLanguage('en');
    addTearDown(() => setApplicationLanguage('zh'));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        capture,
        theme: buildProductTheme(),
      ),
    );
    await tester.pumpAndSettle();
    await startProductCapture(tester);
    final toggle = find.byKey(const Key('toggle-product-recording-pause'));
    final finish = find.byKey(const Key('end-product-recording'));
    for (final label in ['Pause', 'Resume']) {
      expect(
        find.descendant(of: toggle, matching: find.text(label)),
        findsOneWidget,
      );
      expect(toggle.hitTestable(), findsOneWidget);
      expect(finish.hitTestable(), findsOneWidget);
      expect(tester.getSize(finish).height, tester.getSize(toggle).height);
      expect(tester.takeException(), isNull);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
    expect(capture.current.state, 'recording');
    expect(capture.recordingResumeCount, 1);
  });

  for (final initialPermission in [
    ProductPermissionStatus.notDetermined,
    ProductPermissionStatus.notGranted,
  ]) {
    testWidgets(
      'home waits for $initialPermission authorization before starting',
      (tester) async {
        final completion = Completer<void>();
        final system = FakeProductSystemGateway(
          microphonePermission: initialPermission,
        )..requestCompletion = completion.future;
        final capture = FakeCaptureGateway();
        await tester.pumpWidget(
          productTestApp(FakeSessionRepository(), capture, system: system),
        );
        await tester.pumpAndSettle();
        expect(system.requestedPermissions, isEmpty);
        await tester.tap(find.byKey(const Key('product-primary-action')));
        await tester.pump();
        expect(system.requestedPermissions, [ProductPermission.microphone]);
        expect(capture.startTitles, isEmpty);
        expect(
          tester
              .widget<FloatingActionButton>(
                find.byKey(const Key('product-primary-action')),
              )
              .onPressed,
          isNull,
        );
        expect(find.byKey(const Key('product-capture-page')), findsNothing);
        completion.complete();
        await tester.pumpAndSettle();
        expect(capture.startTitles, hasLength(1));
        expect(capture.current.state, 'recording');
        expect(system.requestedPermissions, [ProductPermission.microphone]);
      },
    );
  }

  testWidgets(
    'home denial does not record and a later authorized retry starts',
    (tester) async {
      final system = FakeProductSystemGateway(
        microphonePermission: ProductPermissionStatus.notGranted,
      )..requestOutcome = ProductPermissionStatus.notGranted;
      final capture = FakeCaptureGateway();
      await tester.pumpWidget(
        productTestApp(FakeSessionRepository(), capture, system: system),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-primary-action')));
      await tester.pumpAndSettle();
      expect(capture.startTitles, isEmpty);
      expect(find.text('未获得麦克风权限，你可以再次点击授权。'), findsOneWidget);
      system.requestOutcome = ProductPermissionStatus.authorized;
      await tester.tap(find.byKey(const Key('product-primary-action')));
      await tester.pumpAndSettle();
      expect(capture.startTitles, hasLength(1));
      expect(system.requestedPermissions, [
        ProductPermission.microphone,
        ProductPermission.microphone,
      ]);
    },
  );

  testWidgets(
    'home identifies unavailable microphone input after permission is granted',
    (tester) async {
      final capture = FakeCaptureGateway()
        ..startError = PlatformException(
          code: 'RecordingRuntimeError',
          details: 'audio_input_unavailable',
        );
      await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await startProductCapture(tester);
      expect(find.text(l10n.recordAudioInputUnavailable), findsOneWidget);
      expect(find.text(l10n.someLocalDataCouldNotBeRead), findsNothing);
      expect(find.byKey(const Key('product-capture-duration')), findsNothing);
    },
  );

  testWidgets('granting microphone on retry clears the previous denial', (
    tester,
  ) async {
    final system = FakeProductSystemGateway(
      microphonePermission: ProductPermissionStatus.notDetermined,
    )..requestOutcome = ProductPermissionStatus.notGranted;
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(
      productTestApp(FakeSessionRepository(), capture, system: system),
    );
    await tester.pumpAndSettle();
    final record = find.byKey(const Key('product-primary-action'));
    await tester.tap(record);
    await tester.pumpAndSettle();
    expect(find.text(l10n.viewPermissions), findsOneWidget);
    expect(capture.startTitles, isEmpty);

    system.requestOutcome = ProductPermissionStatus.authorized;
    await tester.tap(record);
    await tester.pumpAndSettle();
    expect(capture.startTitles, hasLength(1));
    expect(find.byKey(const Key('product-capture-duration')), findsOneWidget);
    expect(find.text(l10n.viewPermissions), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets(
    'home rechecks a revoked grant and does not misreport unavailable capture as denial',
    (tester) async {
      final system = FakeProductSystemGateway();
      final capture = FakeCaptureGateway()
        ..startError = UnsupportedError('no native recorder');
      await tester.pumpWidget(
        productTestApp(FakeSessionRepository(), capture, system: system),
      );
      await tester.pumpAndSettle();
      system.microphonePermission = ProductPermissionStatus.denied;
      await tester.tap(find.byKey(const Key('product-primary-action')));
      await tester.pumpAndSettle();
      expect(capture.startTitles, isEmpty);
      expect(system.requestedPermissions, isEmpty);
      expect(find.text('麦克风未授权，请在系统设置中开启。'), findsOneWidget);
      system.microphonePermission = ProductPermissionStatus.authorized;
      await tester.tap(find.byKey(const Key('product-primary-action')));
      await tester.pumpAndSettle();
      expect(find.text('当前版本尚未接入此设备的录音功能。'), findsOneWidget);
      expect(find.text('查看权限'), findsNothing);
      expect(capture.startTitles, hasLength(1));
    },
  );

  test(
    'camera permission uses the same gate and cannot start camera after denial',
    () async {
      final system = FakeProductSystemGateway(
        cameraPermission: ProductPermissionStatus.notDetermined,
      )..requestOutcome = ProductPermissionStatus.denied;
      final capture = FakeCaptureGateway();
      final coordinator = AppCoordinator(
        captureGateway: capture,
        sessionRepository: FakeSessionRepository(),
        systemGateway: system,
      );
      addTearDown(coordinator.dispose);
      await coordinator.startRecording('test');
      await expectLater(
        coordinator.openCamera(),
        throwsA(isA<ProductPermissionException>()),
      );
      expect(system.requestedPermissions, [ProductPermission.camera]);
      expect(capture.cameraCount, 0);
      expect(capture.current.state, 'recording');
    },
  );

  testWidgets('home permission read failure never starts recording', (
    tester,
  ) async {
    final system = FakeProductSystemGateway();
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(
      productTestApp(FakeSessionRepository(), capture, system: system),
    );
    await tester.pumpAndSettle();
    system.overviewError = StateError('read failed');
    await tester.tap(find.byKey(const Key('product-primary-action')));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法读取麦克风权限，请重试。'), findsOneWidget);
    expect(capture.startTitles, isEmpty);
    expect(system.requestedPermissions, isEmpty);
  });

  testWidgets(
    'note locks the submitted draft and restores it after a failed write',
    (tester) async {
      final capture = _DelayedThought();
      await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await startProductCapture(tester);
      await tester.tap(find.byKey(const Key('product-capture-thought')));
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('product-thought-input'));
      final save = find.byKey(const Key('save-product-thought'));
      expect(find.textContaining('随想会插入'), findsNothing);
      expect(find.textContaining('0/4000'), findsNothing);
      expect(tester.widget<TextField>(input).decoration?.hintText, isNull);
      const draft = '保留这句话';
      const revised = '$draft，也保留补充';
      await tester.enterText(input, draft);
      await tester.pump();
      await tester.tap(save);
      await tester.pump();
      expect(tester.widget<TextField>(input).readOnly, isTrue);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      capture.write.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).readOnly, isFalse);
      expect(tester.widget<TextField>(input).controller!.text, draft);
      expect(find.text(l10n.theNoteWasNotSavedYourText), findsOneWidget);
      await tester.enterText(input, revised);
      await tester.pump();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(capture.thoughts, [revised]);
      expect(find.text(l10n.noteSavedBrief), findsNothing);
    },
  );

  testWidgets('commits photo thought and bookmark before showing them', (
    tester,
  ) async {
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await startProductCapture(tester);

    await tester.tap(find.byKey(const Key('product-capture-bookmark')));
    await tester.pumpAndSettle();
    expect(capture.bookmarkCount, 1);
    final bookmarkCard = find.byKey(
      const ValueKey('product-timeline-evt_bookmark_1'),
    );
    await tester.scrollUntilVisible(bookmarkCard, 180);
    expect(bookmarkCard, findsOneWidget);
    expect(
      find.descendant(of: bookmarkCard, matching: find.text('重点')),
      findsOneWidget,
    );

    await tester.ensureVisible(
      find.byKey(const Key('product-capture-thought')),
    );
    await tester.tap(find.byKey(const Key('product-capture-thought')));
    await tester.pumpAndSettle();
    final saveThought = tester.widget<FilledButton>(
      find.byKey(const Key('save-product-thought')),
    );
    expect(saveThought.onPressed, isNull);
    final openedAt = capture.current.committedSamples;
    capture.current = CaptureSnapshot.fromMap({
      'state': 'recording',
      'directory': capture.current.directory,
      'sessionId': capture.current.sessionId,
      'committedMs': 32000,
      'capturedMs': 32200,
    });
    capture.emit(capture.current);
    await tester.enterText(
      find.byKey(const Key('product-thought-input')),
      '先确认用户真正需要什么。',
    );
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('save-product-thought')));
    await tester.tap(find.byKey(const Key('save-product-thought')));
    await tester.pumpAndSettle();
    expect(capture.thoughts, ['先确认用户真正需要什么。']);
    expect(capture.timelineItems.last.sampleOffset, openedAt);
    await tester.scrollUntilVisible(find.text('先确认用户真正需要什么。'), 180);
    expect(find.text('先确认用户真正需要什么。'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('product-capture-photo')));
    await tester.tap(find.byKey(const Key('product-capture-photo')));
    await tester.pumpAndSettle();
    expect(find.text('拍照时，录音会继续'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm-open-product-camera')));
    await tester.pumpAndSettle();
    expect(capture.cameraCount, 1);
    final imageCard = find.byKey(
      const ValueKey('product-timeline-evt_image_1'),
    );
    await tester.scrollUntilVisible(imageCard, 180);
    expect(imageCard, findsOneWidget);
    expect(
      find.descendant(of: imageCard, matching: find.text('照片')),
      findsOneWidget,
    );
  });

  testWidgets('never exposes failed capture events as playable anchors', (
    tester,
  ) async {
    final experience = FakeSessionExperienceGateway(
      timeline: [
        TimelineItem.fromMap({
          'kind': 'captureEvent',
          'eventId': 'evt_failed_thought',
          'type': 'thought',
          'captureState': 'failed',
          'sampleOffset': 32000,
          'atMs': 2000,
          'text': '未提交的随想',
        }),
        TimelineItem.fromMap({
          'kind': 'captureEvent',
          'eventId': 'evt_failed_image',
          'type': 'image',
          'captureState': 'failed',
          'sampleOffset': 48000,
          'atMs': 3000,
        }),
      ],
    );
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();

    expect(find.text('此项未保存，无法从这里回听。'), findsNWidgets(2));
    final thoughtCard = find.byKey(
      const ValueKey('product-timeline-evt_failed_thought'),
    );
    final thoughtTap = tester.widget<InkWell>(
      find.descendant(of: thoughtCard, matching: find.byType(InkWell)).first,
    );
    expect(thoughtTap.onTap, isNull);
    final imagePlay = tester.widget<TextButton>(
      find.byKey(const ValueKey('play-image-evt_failed_image')),
    );
    expect(imagePlay.onPressed, isNull);
    final imagePreview = tester.widget<InkWell>(
      find.byKey(const ValueKey('open-image-')),
    );
    expect(imagePreview.onTap, isNull);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('open-image-')),
        matching: find.text(l10n.originalPhotoUnavailable),
      ),
      findsOneWidget,
    );
    expect(experience.lastPlaybackSample, -1);
  });

  testWidgets(
    'shows committed live transcripts directly in the recording timeline',
    (tester) async {
      final capture = FakeCaptureGateway();
      capture.timelineItems.add(
        TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'capture_transcript_1',
          'sampleOffset': 16000,
          'startMs': 1000,
          'endMs': 2000,
          'text': '这是一段已提交的实时转写。',
        }),
      );
      await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await startProductCapture(tester);

      await tester.drag(
        find.byKey(const Key('product-capture-page')),
        const Offset(0, -360),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('product-timeline-capture_transcript_1')),
        findsOneWidget,
      );
      final captureTime = find.byKey(
        const ValueKey('timeline-time-capture_transcript_1'),
      );
      final captureRail = find.byKey(
        const ValueKey('timeline-rail-capture_transcript_1'),
      );
      final captureContent = find.byKey(
        const ValueKey('product-timeline-capture_transcript_1'),
      );
      expect(captureTime, findsOneWidget);
      expect(captureRail, findsOneWidget);
      final captureContentRect = tester.getRect(captureContent);
      expect(
        tester.getCenter(captureTime).dx,
        inInclusiveRange(captureContentRect.left, captureContentRect.right),
      );
      expect(
        tester.getCenter(captureRail).dx,
        lessThan(captureContentRect.left),
      );
      expect(
        tester.getBottomLeft(captureTime).dy,
        lessThan(tester.getTopLeft(find.text('这是一段已提交的实时转写。')).dy),
      );
      expect(find.byKey(const Key('capture-fulltext-tab')), findsNothing);
      expect(find.byKey(const Key('capture-timeline-tab')), findsNothing);
      expect(find.text('这是一段已提交的实时转写。'), findsOneWidget);
      expect(find.byKey(const Key('product-capture-photo')), findsOneWidget);
      expect(find.byKey(const Key('end-product-recording')), findsOneWidget);
    },
  );

  testWidgets('live timeline follows new items until the user scrolls away', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final capture = FakeCaptureGateway();
    capture.timelineItems.addAll(
      List.generate(8, (index) => captureTranscript(index)),
    );
    await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await startProductCapture(tester);

    final captureList = find.byKey(const Key('product-capture-page'));
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: captureList, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    expect(scrollable.position.extentAfter, lessThan(1));

    scrollable.position.jumpTo(
      (scrollable.position.maxScrollExtent - 320).clamp(
        0,
        scrollable.position.maxScrollExtent,
      ),
    );
    ScrollUpdateNotification(
      metrics: scrollable.position,
      context: tester.element(captureList),
      dragDetails: DragUpdateDetails(
        globalPosition: Offset.zero,
        delta: Offset(0, 20),
        primaryDelta: 20,
      ),
      scrollDelta: -20,
    ).dispatch(tester.element(captureList));
    await tester.pump();
    expect(scrollable.position.extentAfter, greaterThan(24));
    expect(find.byKey(const Key('capture-jump-to-latest')), findsOneWidget);
    final pausedOffset = scrollable.position.pixels;

    capture.timelineItems.add(captureTranscript(8));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(scrollable.position.pixels, closeTo(pausedOffset, 1));
    expect(find.byKey(const Key('capture-jump-to-latest')), findsOneWidget);

    await tester.tap(find.byKey(const Key('capture-jump-to-latest')));
    await tester.pumpAndSettle();
    expect(scrollable.position.extentAfter, lessThan(1));
    expect(
      find.byKey(const ValueKey('product-timeline-capture_transcript_8')),
      findsOneWidget,
    );
  });

  testWidgets(
    'Android interruption offers explicit resume without changing iOS behavior',
    (tester) async {
      final capture = FakeCaptureGateway(startState: 'interrupted');
      await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await startProductCapture(tester);
      expect(find.byTooltip(l10n.waitingToResume), findsOneWidget);
      capture.current = CaptureSnapshot.fromMap({
        'state': 'interrupted',
        'canResumeAfterInterruption': true,
        'sessionId': 'session_active',
        'directory': '/tmp/session_active',
        'capturedMs': 2000,
        'committedMs': 2000,
      });
      capture.emit(capture.current);
      await tester.pumpAndSettle();
      expect(find.byTooltip('继续录音'), findsOneWidget);
      await tester.tap(find.byKey(const Key('toggle-product-recording-pause')));
      await tester.pumpAndSettle();
      expect(capture.recordingResumeCount, 1);
      expect(capture.current.sessionId, 'session_active');
      expect(capture.current.state, 'recording');
    },
  );

  testWidgets('disables atomic capture actions while audio is interrupted', (
    tester,
  ) async {
    final capture = FakeCaptureGateway(startState: 'interrupted');
    await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await startProductCapture(tester);

    expect(
      find.text(l10n.recordingIsInterruptedWaitingForTheSystem),
      findsOneWidget,
    );
    final photoInkWell = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const Key('product-capture-photo')),
        matching: find.byType(InkWell),
      ),
    );
    final thoughtInkWell = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const Key('product-capture-thought')),
        matching: find.byType(InkWell),
      ),
    );
    final bookmarkInkWell = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const Key('product-capture-bookmark')),
        matching: find.byType(InkWell),
      ),
    );
    expect(photoInkWell.onTap, isNull);
    expect(thoughtInkWell.onTap, isNull);
    expect(bookmarkInkWell.onTap, isNull);
  });

  testWidgets(
    'user pause freezes the sample anchor and resume keeps the same session',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final capture = FakeCaptureGateway();
      await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await startProductCapture(tester);

      final sessionId = capture.current.sessionId;
      // Pausing first flushes the in-memory tail, so the durable pause anchor
      // must equal the last captured sample rather than the prior high-water.
      final sampleAnchor = capture.current.capturedMs * 16;
      await tester.tap(find.byKey(const Key('toggle-product-recording-pause')));
      await tester.pumpAndSettle();

      expect(capture.recordingPauseCount, 1);
      expect(capture.current.state, 'paused');
      expect(capture.current.sessionId, sessionId);
      expect(capture.current.capturedMs, capture.current.committedMs);
      expect(find.text(l10n.recordingPaused), findsWidgets);
      expect(find.text(l10n.youCanStillAddPhotosNotesAnd), findsOneWidget);
      expect(find.byTooltip('继续录音'), findsOneWidget);
      expect(capture.timelineItems.last.sampleOffset, sampleAnchor);

      final bookmarkInkWell = tester.widget<InkWell>(
        find.descendant(
          of: find.byKey(const Key('product-capture-bookmark')),
          matching: find.byType(InkWell),
        ),
      );
      expect(bookmarkInkWell.onTap, isNotNull);
      await tester.tap(find.byKey(const Key('product-capture-bookmark')));
      await tester.pumpAndSettle();
      expect(capture.bookmarkCount, 1);
      expect(capture.timelineItems.last.sampleOffset, sampleAnchor);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('返回首页并保持暂停？'), findsOneWidget);
      await tester.tap(find.text('留在这里'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('toggle-product-recording-pause')));
      await tester.pumpAndSettle();

      expect(capture.recordingResumeCount, 1);
      expect(capture.current.state, 'recording');
      expect(capture.current.sessionId, sessionId);
      expect(capture.current.committedMs * 16, sampleAnchor);
      final pauseEvents = capture.timelineItems.where(
        (item) =>
            item.type == 'user_pause_began' || item.type == 'user_pause_ended',
      );
      expect(pauseEvents, hasLength(2));
      expect(pauseEvents.map((item) => item.sampleOffset).toSet(), {
        sampleAnchor,
      });
      expect(find.byTooltip('暂停录音'), findsOneWidget);
    },
  );

  testWidgets('a paused recording can still stop and save', (tester) async {
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await startProductCapture(tester);

    await tester.tap(find.byKey(const Key('toggle-product-recording-pause')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();

    expect(find.text(l10n.audioIsPausedMomentAIWillSaveThe), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pumpAndSettle();

    expect(capture.stopCount, 1);
    expect(capture.current.state, 'completed');
    expect(capture.current.rpoMs, 0);
  });

  testWidgets('keeps capture controls usable at 390pt width', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      productTestApp(FakeSessionRepository(), FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();
    await startProductCapture(tester);

    expect(find.byKey(const Key('product-capture-photo')), findsOneWidget);
    expect(find.byKey(const Key('product-capture-thought')), findsOneWidget);
    expect(find.byKey(const Key('product-capture-bookmark')), findsOneWidget);
    expect(find.byKey(const Key('end-product-recording')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _DelayedThought extends FakeCaptureGateway {
  final write = Completer<void>();

  @override
  Future<Map<Object?, Object?>> addThought(
    String text, {
    ThoughtAnchor? anchor,
  }) async {
    if (!write.isCompleted) {
      await write.future;
      throw StateError('simulated write failure');
    }
    return super.addThought(text, anchor: anchor);
  }
}
