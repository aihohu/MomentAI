import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/session_detail_controller.dart';
import 'package:momentai/product/widgets/virtual_full_text.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

void main() {
  final playerOutput = Platform.environment['MOMENT_PLAYER_ACCEPTANCE_OUTPUT'];
  if (playerOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  for (final language in ['zh', 'en']) {
    testWidgets(
      'playback stays readable and reachable at 320pt and 2x text ($language)',
      (tester) async {
        setApplicationLanguage(language);
        addTearDown(() => setApplicationLanguage('zh'));
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            productTestApp(FakeSessionRepository(), FakeCaptureGateway()),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('product-session-session_2')),
            150,
            scrollable: find
                .descendant(
                  of: find.byKey(const PageStorageKey('product-home')),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('product-session-session_2')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('product-playback-toggle')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          for (final key in [
            'product-playback-position',
            'product-playback-status',
          ]) {
            final label = find.byKey(Key(key));
            expect(label, findsOneWidget);
            expect(
              find.ancestor(of: label, matching: find.byType(FittedBox)),
              findsNothing,
            );
            expect(tester.getRect(label).right, lessThanOrEqualTo(320));
          }
          for (final key in [
            'product-playback-toggle',
            'product-playback-back15',
            'product-playback-forward15',
            'product-playback-sound',
            'product-playback-speed',
            'product-session-ai',
          ]) {
            final rect = tester.getRect(find.byKey(Key(key)));
            expect(rect.width, greaterThanOrEqualTo(48));
            expect(rect.height, greaterThanOrEqualTo(48));
            expect(rect.bottom, lessThanOrEqualTo(568));
          }
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await tester.tap(find.byKey(const Key('product-playback-sound')));
          await tester.pumpAndSettle();
          await tester.ensureVisible(
            find.byKey(const Key('product-playback-stop')),
          );
          await tester.tap(find.byKey(const Key('product-playback-stop')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await tester.tap(
            find.text(language == 'en' ? 'Settings' : '设置').last,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.tap(find.text(language == 'en' ? 'Home' : '首页').last);
          await tester.pumpAndSettle();
          await startProductCapture(tester);
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('end-product-recording')).hitTestable(),
            findsOneWidget,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  for (final width in [402, 390, 320]) {
    testWidgets(
      'detail player keeps the interview position at ${width}px',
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
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        if (width == 402 && defaultTargetPlatform == TargetPlatform.iOS) {
          const insets = FakeViewPadding(top: 62, bottom: 34);
          tester.view.padding = insets;
          tester.view.viewPadding = insets;
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewPadding);
        }
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        const durationMs = 136000;
        final bookmark = TimelineItem.fromMap({
          'kind': 'captureEvent',
          'eventId': 'mark_14',
          'type': 'bookmark',
          'captureState': 'committed',
          'sampleOffset': 14 * 16000,
          'atMs': 14000,
        });
        final experience = FakeSessionExperienceGateway(
          playbackDurationMs: durationMs,
          timeline: [...interviewTimeline(), bookmark]
            ..sort((a, b) => a.sampleOffset.compareTo(b.sampleOffset)),
        );
        final app = productTestApp(
          FakeSessionRepository(
            initialItems: [
              sessionSummary(
                id: 'session_2',
                title: '周五产品访谈',
                startedAt: DateTime(2026, 11, 27),
                durationMs: durationMs,
              ),
            ],
          ),
          FakeCaptureGateway(),
          experience: experience,
          theme: playerOutput == null
              ? null
              : acceptanceTheme(buildProductTheme()),
        );
        await tester.pumpWidget(
          RepaintBoundary(key: acceptanceRenderBoundary, child: app),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String id) async {
          await tester.tap(find.byKey(ValueKey(id)));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        Future<void> changeView(String tab) async {
          final scrollable = find
              .descendant(
                of: find.byKey(const Key('product-session-detail')),
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is Scrollable && w.axisDirection == AxisDirection.down,
                ),
              )
              .first;
          await tester.scrollUntilVisible(
            find.byKey(Key(tab)),
            -180,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();
          await tap(tab);
        }

        await tap('product-session-session_2');
        final play = find.byKey(const Key('product-playback-toggle'));
        final isIos =
            Theme.of(tester.element(play)).platform == TargetPlatform.iOS;
        final target = isIos ? 44.0 : 48.0;
        expect(
          tester.getSize(play),
          const Size.square(ProductMetrics.rowHeight),
        );
        final slider = tester.getRect(
          find.byKey(const Key('product-playback-slider')),
        );
        final elapsed = tester.getRect(
          find.byKey(const Key('product-playback-position')),
        );
        final total = tester.getRect(
          find.byKey(const Key('product-playback-status')),
        );
        expect(elapsed.left, closeTo(width - total.right, 1));
        expect(elapsed.right, lessThan(total.left));
        expect(elapsed.top, closeTo(total.top, 1));
        if (width >= 390) {
          expect(
            elapsed.left,
            closeTo(slider.left + ProductMetrics.inlineGap, 1),
          );
          expect(
            total.right,
            closeTo(slider.right - ProductMetrics.inlineGap, 1),
          );
        }
        expect(elapsed.top, greaterThan(slider.center.dy));
        expect(tester.getCenter(play).dx, closeTo(width / 2, 1));
        final actions = [
          'product-playback-speed',
          'product-playback-back15',
          'product-playback-toggle',
          'product-playback-forward15',
          'product-session-ai',
        ];
        for (final id in ['product-playback-sound', ...actions]) {
          final control = find.byKey(Key(id));
          expect(control.hitTestable(), findsOneWidget, reason: id);
          expect(
            tester.getSize(control).width,
            greaterThanOrEqualTo(target),
            reason: id,
          );
          expect(
            tester.getSize(control).height,
            greaterThanOrEqualTo(target),
            reason: id,
          );
        }
        Rect rect(String id) => tester.getRect(find.byKey(Key(id)));
        final back = rect('product-playback-back15');
        final forward = rect('product-playback-forward15');
        final sound = rect('product-playback-sound');
        final speed = rect('product-playback-speed');
        final toggle = tester.getRect(play);
        final ask = rect('product-session-ai');
        expect(back.right, lessThan(slider.left));
        expect(forward.left, greaterThan(slider.right));
        expect(back.center.dy, closeTo(slider.center.dy, 1));
        expect(forward.center.dy, closeTo(slider.center.dy, 1));
        expect(
          slider.left - back.right,
          closeTo(forward.left - slider.right, 1),
        );
        expect(toggle.top, greaterThanOrEqualTo(elapsed.bottom));
        expect(speed.center.dy, closeTo(toggle.center.dy, 1));
        expect(sound.center.dy, closeTo(toggle.center.dy, 1));
        expect(ask.center.dy, closeTo(toggle.center.dy, 1));
        expect(
          speed.left - sound.right,
          greaterThanOrEqualTo(ProductMetrics.inlineGap),
        );
        expect(speed.right, lessThan(toggle.left));
        expect(ask.left, greaterThan(toggle.right));
        if (width >= 390) {
          expect(ask.width, greaterThanOrEqualTo(104));
          expect(
            toggle.left - speed.right,
            closeTo(ask.left - toggle.right, 1),
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('product-session-ai')),
              matching: find.text(l10n.homeAskAi),
            ),
            findsOneWidget,
          );
        }
        await tap('product-playback-forward15');
        expect(experience.lastPlaybackSample, -1);
        await tap('product-playback-back15');
        await tap('product-playback-forward15');
        if (playerOutput != null) {
          await saveAcceptanceFrame(
            tester,
            playerOutput,
            width,
            isIos ? 'detail-ios' : 'detail',
          );
        }
        final mark = find.byKey(const Key('product-timeline-mark_14'));
        final list = find
            .descendant(
              of: find.byKey(const Key('product-session-detail')),
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first;
        await tester.scrollUntilVisible(mark, 160, scrollable: list);
        final markFill = tester.widget<Material>(mark).color;
        expect(markFill, tester.element(mark).productColors.tertiaryContainer);
        await tap('product-playback-speed');
        expect(find.byKey(const Key('playback-volume-slider')), findsNothing);
        await tap('playback-speed-1.25');
        await tap('product-playback-toggle');
        expect(experience.current.isPlaying, isTrue);
        expect(experience.current.positionMs, 15000);
        expect(experience.lastStartSpeed, 1.25);
        await tap('product-playback-speed');
        await tap('playback-speed-1.5');
        expect(experience.speedUpdates, [1.5]);
        expect(experience.current.isPlaying, isTrue);
        expect(experience.current.positionMs, 15000);
        await tap('product-playback-back15');
        expect(experience.current.positionMs, 0);
        expect(experience.current.isPlaying, isTrue);
        await tap('product-playback-forward15');
        await tap('product-playback-toggle');
        expect(experience.current.isPaused, isTrue);
        await changeView('detail-fulltext-tab');
        final fullTextMark = find.byKey(const Key('fulltext-event-mark_14'));
        await tester.scrollUntilVisible(fullTextMark, 160, scrollable: list);
        final markBox =
            tester.widget<Container>(fullTextMark).decoration as BoxDecoration;
        expect(markBox.color, markFill);
        expect(experience.current.positionMs, 15000);
        await changeView('detail-ai-summary-tab');
        expect(experience.current.isPaused, isTrue);
        expect(experience.current.positionMs, 15000);
        await changeView('detail-timeline-tab');
        expect(experience.current.positionMs, 15000);
        await tap('product-playback-speed');
        await tap('playback-speed-0.75');
        expect(experience.speedUpdates, [1.5, 0.75]);
        expect(experience.current.isPaused, isTrue);
        expect(experience.current.positionMs, 15000);
        await tap('product-playback-sound');
        expect(find.byKey(const Key('playback-speed-1.25')), findsNothing);
        expect(find.byKey(const Key('playback-volume-slider')), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tap('product-session-ai');
        expect(find.byKey(const Key('ai-attached-session_2')), findsOneWidget);
        await tester.tap(find.byTooltip(l10n.aiHubBackToRecording));
        await tester.pumpAndSettle();
        expect(play, findsOneWidget);
        expect(experience.current.positionMs, 15000);
        // Exercise both clamps while paused, without relying on a native timer.
        experience.emitPlaybackPosition(2000 * 16, state: 'paused');
        await tester.pump();
        await tap('product-playback-back15');
        expect(experience.current.positionMs, 0);
        experience.emitPlaybackPosition(
          (durationMs - 1000) * 16,
          state: 'paused',
        );
        await tester.pump();
        await tap('product-playback-forward15');
        expect(experience.current.positionMs, durationMs);
        expect(experience.current.isPaused, isTrue);
        final scrubber = tester.getRect(
          find.byKey(const Key('product-playback-slider')),
        );
        await tester.dragFrom(
          Offset(scrubber.right - 6, scrubber.center.dy),
          Offset(-scrubber.width / 2 + 6, 0),
        );
        await tester.pumpAndSettle();
        expect(experience.current.positionMs, closeTo(durationMs / 2, 1000));
        expect(experience.current.isPaused, isTrue);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  testWidgets(
    'playback sound panel adjusts, boosts, restores and survives reopening',
    (tester) async {
      final experience = FakeSessionExperienceGateway();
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
      await tester.tap(find.byKey(const Key('product-playback-sound')));
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(
        find.byKey(const Key('playback-volume-slider')),
      );
      slider.onChanged!(0.35);
      await tester.pumpAndSettle();
      expect(experience.soundSettings.volume, 0.35);
      await tester.tap(find.byKey(const Key('playback-enhancement-switch')));
      await tester.pumpAndSettle();
      expect(experience.soundSettings.enhanced, isFalse);
      Navigator.of(
        tester.element(find.byKey(const Key('playback-volume-slider'))),
      ).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      expect(experience.soundSettings.volume, 0.35);
      await tester.tap(find.byKey(const Key('product-playback-sound')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Slider>(find.byKey(const Key('playback-volume-slider')))
            .value,
        0.35,
      );
      await tester.tap(find.byKey(const Key('playback-sound-reset')));
      await tester.pumpAndSettle();
      expect(experience.soundSettings.volume, 1);
      expect(experience.soundSettings.enhanced, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'full text note search plays the capture anchor and returns to its timeline event',
    (tester) async {
      final experience = FakeSessionExperienceGateway();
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
      await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
      await tester.pumpAndSettle();
      await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      await tester.enterText(
        find.byKey(const Key('detail-search-field')),
        '现场随想',
      );
      await tester.pumpAndSettle();
      expect(find.text('1/1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-search-play')));
      await tester.pumpAndSettle();
      expect(experience.lastAnchorId, 'evt_thought_product');
      expect(experience.lastPlaybackSample, 32000);
      expect(experience.lastAnchorType, 'thought');
      await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      final jump = find.byKey(
        const ValueKey('fulltext-event-timeline-evt_thought_product'),
      );
      await tester.ensureVisible(jump);
      await tester.tap(jump);
      await tester.pumpAndSettle();
      expect(find.byType(VirtualFullText), findsNothing);
      final card = find.byKey(
        const ValueKey('product-timeline-evt_thought_product'),
      );
      expect(card.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('saved pause events display without a text payload', (
    tester,
  ) async {
    final event = TimelineItem.fromMap({
      'kind': 'event',
      'type': 'user_pause_began',
      'sequence': 2,
      'sampleOffset': 192000,
    });
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        experience: FakeSessionExperienceGateway(timeline: [event]),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('product-session-session_2')));
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey('product-timeline-${event.playbackId}'));
    expect(
      find.descendant(
        of: row,
        matching: find.text(l10n.microphoneStoppedAudioPositionIsUnchanged),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('00:00:12')),
      findsOneWidget,
    );
  });

  testWidgets(
    'a note made while paused plays at its original recording position',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final capture = FakeCaptureGateway();
      final experience = FakeSessionExperienceGateway(
        timeline: capture.timelineItems,
      );
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          capture,
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();

      Future<void> press(String key) async {
        final target = find.byKey(Key(key));
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await press('home-record');
      await press('toggle-product-recording-pause');
      final anchor = capture.current.committedMs * 16;
      expect(anchor, greaterThan(0));
      await press('product-capture-thought');
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('product-thought-input')),
        '回听这段访谈',
      );
      await tester.pump();
      await press('save-product-thought');
      expect(find.byType(AlertDialog), findsNothing);
      expect(capture.current.state, 'paused');
      final note = capture.timelineItems.singleWhere((item) => item.isThought);
      expect(note.sampleOffset, anchor);
      await press('toggle-product-recording-pause');
      expect(capture.current.state, 'recording');
      await press('end-product-recording');
      await press('confirm-end-product-recording');
      expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
      await press('product-timeline-${note.playbackId}');
      expect(experience.lastAnchorId, note.playbackId);
      expect(experience.lastPlaybackSample, anchor);
    },
  );

  testWidgets('opens raw timeline and plays exact anchor samples', (
    tester,
  ) async {
    final speakerDocument = SpeakerDiarizationDocument(
      sessionId: 'session_2',
      modelId: speakerDiarizationModelId,
      sourceAudioSamples: 2_000_000,
      sampleRate: 16000,
      sourceChunkFingerprint: 'sha256:test',
      createdAt: '2026-09-05T00:00:00Z',
      segments: const [
        SpeakerDiarizationSegment(
          speakerId: 'speaker_1',
          startSample: 0,
          endSample: 2_000_000,
        ),
      ],
      processingMs: 10,
      realTimeFactor: 0.1,
      peakRssBytes: 1,
      windowCount: 1,
    );
    final experience = FakeSessionExperienceGateway(
      speakerSnapshot: SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: speakerDocument,
      ),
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
    expect(find.text('时间线'), findsOneWidget);
    expect(find.byKey(const Key('detail-ai-summary-tab')), findsOneWidget);
    expect(find.byKey(const Key('product-session-ai')), findsOneWidget);
    expect(find.text('说话人分析 · 1 人'), findsNothing);
    expect(find.text('说话人 1'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('这是一条产品转写。'),
      120,
      scrollable: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    expect(find.text('这是一条产品转写。'), findsOneWidget);
    expect(find.byKey(const Key('product-playback-slider')), findsOneWidget);
    final historyTime = find.byKey(
      const ValueKey('timeline-time-seg_product_1'),
    );
    final historyRail = find.byKey(
      const ValueKey('timeline-rail-seg_product_1'),
    );
    final historyContent = find.byKey(
      const ValueKey('product-timeline-seg_product_1'),
    );
    expect(historyTime, findsOneWidget);
    expect(historyRail, findsOneWidget);
    final historyContentRect = tester.getRect(historyContent);
    expect(
      tester.getCenter(historyTime).dx,
      inInclusiveRange(historyContentRect.left, historyContentRect.right),
    );
    expect(tester.getCenter(historyRail).dx, lessThan(historyContentRect.left));
    expect(
      tester.getBottomLeft(historyTime).dy,
      lessThan(tester.getTopLeft(find.text('这是一条产品转写。')).dy),
    );

    final initialPlaybackButton = tester.widget<IconButton>(
      find.byKey(const Key('product-playback-toggle')),
    );
    expect(initialPlaybackButton.onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('product-playback-toggle')));
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 0);
    expect(experience.lastAnchorId, 'session_2');
    expect(experience.lastAnchorType, 'session');
    await tester.tap(find.byKey(const Key('product-playback-sound')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('product-playback-stop')));
    await tester.tap(find.byKey(const Key('product-playback-stop')));
    await tester.pumpAndSettle();

    final transcriptCard = find.byKey(
      const ValueKey('product-timeline-seg_product_1'),
    );
    await tester.ensureVisible(transcriptCard);
    await tester.pumpAndSettle();
    await tester.tap(transcriptCard);
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 16000);
    expect(experience.lastAnchorType, 'transcript');
    expect(find.byKey(const Key('product-playback-slider')), findsOneWidget);

    await tester.drag(
      find.descendant(
        of: find.byKey(const Key('product-session-detail')),
        matching: find.byType(ListView),
      ),
      const Offset(0, 600),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
    await tester.pumpAndSettle();
    expect(find.text('连续全文'), findsOneWidget);
    expect(find.textContaining('这是一条产品转写。'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('play-fulltext-seg_product_1')),
      findsNothing,
    );
    expect(find.byKey(const Key('speaker-full-text-content')), findsNothing);
    expect(find.byKey(const Key('correct-speaker-count')), findsNothing);
    expect(
      tester.widget<VirtualFullText>(find.byType(VirtualFullText)).text,
      startsWith('这是一条产品转写。'),
    );

    await tester.tap(find.byKey(const Key('detail-timeline-tab')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('product-playback-toggle')));
    await tester.pumpAndSettle();
    expect(experience.pauseCount, 1);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('play-image-evt_image_product')),
      300,
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('play-image-evt_image_product')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('play-image-evt_image_product')),
    );
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 64000);
    expect(experience.lastAnchorType, 'image');

    final imagePreview = find.byKey(
      const ValueKey('open-image-/tmp/missing-product-image.jpg'),
    );
    await tester.ensureVisible(imagePreview);
    await tester.pumpAndSettle();
    await tester.tap(imagePreview);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('play-from-original-image')), findsOneWidget);
    final photo = tester.widget<Image>(
      find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.byType(Image),
      ),
    );
    expect(find.text('00:00:04'), findsOneWidget);
    await tester.tap(find.byKey(const Key('play-from-original-image')));
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 64000);
    expect(experience.lastAnchorType, 'image');

    await tester.drag(
      find.byKey(const Key('product-playback-slider')),
      const Offset(80, 0),
    );
    await tester.pumpAndSettle();
    expect(experience.seekCount, 1);
    expect(experience.current.positionSample, greaterThan(64000));

    // Render the viewer's actual failure state without waiting for operating
    // system file IO inside the widget test's fake clock.
    await tester.pumpWidget(
      MaterialApp(
        key: const ValueKey('original-photo-error'),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => photo.errorBuilder!(
            context,
            const FileSystemException('Missing file'),
            null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.originalPhotoUnavailable), findsOneWidget);
  });

  test(
    'tapping a bookmark keeps it selected among simultaneous timeline events',
    () async {
      TimelineItem event(String id, int seconds, String type) =>
          TimelineItem.fromMap({
            'eventId': id,
            'kind': 'captureEvent',
            'type': type,
            'captureState': 'committed',
            'sampleOffset': seconds * 16000,
          });
      final bookmark = event('mark_tea', 21, 'bookmark');
      final resume = event('resume_tea', 21, 'recordingResumed');
      final next = event('thought_tea', 25, 'thought');
      final gateway = FakeSessionExperienceGateway(
        timeline: [bookmark, resume, next],
        playbackDurationMs: 34000,
      );
      final controller = SessionDetailController(
        session: sessionSummary(
          id: 'session_2',
          title: '访谈',
          startedAt: DateTime(2026),
          durationMs: 34000,
        ),
        gateway: gateway,
      );
      await controller.initialize();
      addTearDown(controller.dispose);
      await controller.playFrom(bookmark);
      expect(gateway.lastAnchorId, 'mark_tea');
      expect(controller.currentPlaybackItemId, 'mark_tea');
      gateway.emitPlaybackPosition(22 * 16000);
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentPlaybackItemId, 'mark_tea');
      await controller.togglePlayback();
      expect(controller.currentPlaybackItemId, 'mark_tea');
      await controller.seekToMs(22000);
      expect(controller.currentPlaybackItemId, 'resume_tea');
      await controller.playFrom(bookmark);
      gateway.emitPlaybackPosition(25 * 16000);
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentPlaybackItemId, 'thought_tea');
      await controller.playFrom(resume);
      expect(controller.currentPlaybackItemId, 'resume_tea');
    },
  );

  testWidgets(
    'playback follows position samples until manual scrolling pauses it',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final timeline = List<TimelineItem>.generate(
        14,
        (index) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'playback_segment_$index',
          'sampleOffset': index * 16000,
          'endSample': (index + 1) * 16000,
          'startMs': index * 1000,
          'endMs': (index + 1) * 1000,
          'text': '播放跟随测试第 ${index + 1} 段，保留真实 sample 锚点。',
        }),
      );
      final experience = FakeSessionExperienceGateway(timeline: timeline);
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

      final first = find.byKey(
        const ValueKey('product-timeline-playback_segment_0'),
      );
      await tester.scrollUntilVisible(first, 180);
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(experience.lastAnchorId, 'playback_segment_0');

      experience.emitPlaybackPosition(9 * 16000);
      await tester.pumpAndSettle();
      final ninth = find.byKey(
        const ValueKey('product-timeline-playback_segment_9'),
      );
      expect(ninth, findsOneWidget);
      expect(tester.widget<Material>(ninth).color, ProductColors.forestSoft);
      expect(experience.lastAnchorId, 'playback_segment_0');

      final detailList = find.descendant(
        of: find.byKey(const Key('product-session-detail')),
        matching: find.byType(ListView),
      );
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: detailList, matching: find.byType(Scrollable)),
      );
      await tester.drag(detailList, const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail-return-to-playback')),
        findsOneWidget,
      );
      final pausedOffset = scrollable.position.pixels;

      experience.emitPlaybackPosition(12 * 16000);
      await tester.pump(const Duration(milliseconds: 300));
      expect(scrollable.position.pixels, closeTo(pausedOffset, 1));
      expect(
        find.byKey(const Key('detail-return-to-playback')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('detail-return-to-playback')));
      await tester.pumpAndSettle();
      final twelfth = find.byKey(
        const ValueKey('product-timeline-playback_segment_12'),
      );
      expect(twelfth, findsOneWidget);
      expect(tester.widget<Material>(twelfth).color, ProductColors.forestSoft);
      expect(find.byKey(const Key('detail-return-to-playback')), findsNothing);

      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      expect(experience.pauseCount, 1);
      expect(tester.widget<Material>(twelfth).color, ProductColors.forestSoft);
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      expect(experience.resumeCount, 1);
      expect(tester.widget<Material>(twelfth).color, ProductColors.forestSoft);
    },
  );

  testWidgets(
    'playback follow materializes timeline pages beyond fifty items',
    (tester) async {
      final timeline = List<TimelineItem>.generate(
        65,
        (index) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'paged_segment_$index',
          'sampleOffset': index * 16000,
          'endSample': (index + 1) * 16000,
          'startMs': index * 1000,
          'endMs': (index + 1) * 1000,
          'text': '分页播放跟随第 ${index + 1} 段。',
        }),
      );
      final experience = FakeSessionExperienceGateway(timeline: timeline);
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
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();

      experience.emitPlaybackPosition(60 * 16000);
      await tester.pumpAndSettle();

      final target = find.byKey(
        const ValueKey('product-timeline-paged_segment_60'),
      );
      expect(target, findsOneWidget);
      expect(tester.widget<Material>(target).color, ProductColors.forestSoft);
    },
  );
}
