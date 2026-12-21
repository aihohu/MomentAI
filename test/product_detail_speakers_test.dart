import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/l10n/language_controller.dart';
import 'package:momentai/product/product_shell.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/session_detail_controller.dart';
import 'package:momentai/product/widgets/virtual_full_text.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';
import 'support/product/transfer.dart';

void main() {
  final speakerOutput =
      Platform.environment['MOMENT_SPEAKER_ACCEPTANCE_OUTPUT'];
  if (speakerOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  testWidgets(
    'open recording updates cached speaker labels after locale changes',
    (tester) async {
      final languages = LanguageController(
        store: MemoryLanguagePreferences(),
        systemLocale: () => const Locale('zh'),
        nativeSync: (_) async {},
      );
      await languages.initialize();
      addTearDown(languages.dispose);
      addTearDown(() => setApplicationLanguage('zh'));
      final experience = FakeSessionExperienceGateway();
      experience.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: experience.speakerDocument(
          sessionId: 'session_2',
          requestedSpeakerCount: 1,
        ),
      );
      final home = MomentAIProductShell(
        captureGateway: FakeCaptureGateway(),
        sessionRepository: FakeSessionRepository(),
        sessionExperienceGateway: experience,
        systemGateway: FakeProductSystemGateway(),
        transferGateway: FakeTransferGateway(),
      );
      await tester.pumpWidget(
        LanguageScope(
          controller: languages,
          child: AnimatedBuilder(
            animation: languages,
            builder: (context, _) => MaterialApp(
              locale: languages.locale,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: buildProductTheme(),
              home: home,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      expect(find.text('说话人 1'), findsWidgets);
      await languages.select(AppLanguage.en);
      await tester.pumpAndSettle();
      expect(find.text('Speaker 1'), findsWidgets);
      expect(find.text('说话人 1'), findsNothing);
      expect(experience.speakerSnapshot.document!.labels.names, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'speaker edits invalidate cached archives and cannot race a share',
    () async {
      final gateway = FakeSessionExperienceGateway();
      final controller = SessionDetailController(
        session: sessionSummary(
          id: 'session_2',
          title: '样例',
          startedAt: DateTime.utc(2026, 9, 10),
          durationMs: 125000,
        ),
        gateway: gateway,
      );
      addTearDown(controller.dispose);
      final original = gateway.speakerDocument(
        sessionId: 'session_2',
        requestedSpeakerCount: 2,
      );
      controller.speakerDiarization = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: original,
      );
      await controller.generateExport();
      expect(controller.exportResult, isNotNull);
      expect(
        await controller.editSpeakers(
          original,
          const SpeakerEdit.rename('speaker_1', '小林'),
        ),
        isTrue,
      );
      expect(controller.exportResult, isNull);
      await controller.shareExport();
      expect(gateway.shareCount, 0);
      controller.sharing = true;
      expect(
        await controller.editSpeakers(
          controller.speakerDiarization.document!,
          const SpeakerEdit.undo(),
        ),
        isFalse,
      );
      await controller.deleteSpeakerDiarization();
      expect(gateway.speakerDeletionCount, 0);
      controller.sharing = false;
      await controller.generateExport();
      controller.speakerDiarizationBusy = true;
      await controller.shareExport();
      expect(gateway.shareCount, 0);
    },
  );

  testWidgets(
    'other-session speaker completion enables analysis without navigation',
    (tester) async {
      final activity = ValueNotifier(true);
      addTearDown(activity.dispose);
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          backgroundModelWorkActivity: activity,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
      final analyze = find.byKey(const Key('analyze-speakers'));
      expect(tester.widget<OutlinedButton>(analyze).onPressed, isNull);
      activity.value = false;
      await tester.pumpAndSettle();
      expect(tester.widget<OutlinedButton>(analyze).onPressed, isNotNull);
      activity.value = true;
      await tester.pumpAndSettle();
      expect(tester.widget<OutlinedButton>(analyze).onPressed, isNull);
    },
  );

  testWidgets(
    'failed speaker rebuild keeps the old badges and exposes a retry',
    (tester) async {
      final pending = Completer<SpeakerDiarizationDocument>();
      final experience = FakeSessionExperienceGateway(
        speakerAnalysisFuture: pending.future,
      );
      final previous = experience.speakerDocument(
        sessionId: 'session_2',
        requestedSpeakerCount: 2,
      );
      experience.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: previous,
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
      await tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
      await tester.tap(find.byKey(const Key('correct-speaker-count')));
      await tester.pumpAndSettle();
      final confirm = find.byKey(const Key('confirm-speaker-analysis'));
      await tester.ensureVisible(confirm);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(experience.lastForceRebuild, isTrue);
      expect(experience.speakerDeletionCount, 0);
      expect(find.text('说话人分析 · 2 人'), findsOneWidget);
      pending.completeError(StateError('model unavailable'));
      await tester.pumpAndSettle();
      expect(find.text('说话人分析 · 2 人'), findsOneWidget);
      expect(find.byKey(const Key('speaker-rebuild-error')), findsOneWidget);
      expect(find.textContaining('model unavailable'), findsNothing);
      expect(find.textContaining(l10n.speakerAnalysisFailed), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('correct-speaker-count')))
            .onPressed,
        isNotNull,
      );
    },
  );

  for (final width in [390, 320]) {
    testWidgets(
      'speaker review preserves the reader and transport at ${width}px',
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
        final items = [
          TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 'opening',
            'sampleOffset': 16000,
            'endSample': 48000,
            'text': '今天聊聊第一次访谈时的感受。',
          }),
          TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 'answer',
            'sampleOffset': 1200000,
            'endSample': 1232000,
            'text': '我最在意的是回听时能找到原来的位置。',
          }),
        ];
        final gateway = FakeSessionExperienceGateway(timeline: items);
        gateway.speakerSnapshot = SpeakerDiarizationSnapshot(
          status: SpeakerDiarizationStatus.ready,
          document: gateway
              .speakerDocument(sessionId: 'session_2', requestedSpeakerCount: 2)
              .applyEdit(const SpeakerEdit.rename('speaker_1', '主持人'))
              .applyEdit(const SpeakerEdit.rename('speaker_2', '林老师')),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(
                initialItems: [
                  sessionSummary(
                    id: 'session_2',
                    title: '周五产品访谈',
                    durationMs: 125000,
                    startedAt: DateTime(2026, 11, 27),
                  ),
                ],
              ),
              FakeCaptureGateway(),
              experience: gateway,
              theme: speakerOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pumpAndSettle();
        final toggle = find.byKey(const Key('product-playback-toggle'));
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        const resumeAt = 18321;
        gateway.emitPlaybackPosition(resumeAt);
        await tester.pumpAndSettle();
        if (width == 320) {
          await tester.tap(toggle);
          await tester.pumpAndSettle();
        }
        await tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
        final edit = find.byKey(const Key('edit-speaker_2'));
        await Scrollable.ensureVisible(tester.element(edit), alignment: 0.5);
        await tester.pumpAndSettle();
        await tester.tap(edit);
        await tester.pumpAndSettle();
        final preview = find.byKey(const Key('speaker-preview'));
        expect(preview.hitTestable(), findsOneWidget);
        if (speakerOutput != null) {
          await saveAcceptanceFrame(tester, speakerOutput, width, 'editor');
        }
        await tester.tap(preview);
        await tester.pumpAndSettle();
        expect(gateway.current.positionSample, 1000000);
        expect(gateway.lastEndSample, 1080000);
        expect(gateway.lastAnchorType, 'speaker-preview');
        if (width == 390) {
          gateway.emitPlaybackPosition(1080000, state: 'completed');
          await tester.pumpAndSettle();
          expect(gateway.current.positionSample, resumeAt);
          expect(gateway.current.isPlaying, isTrue);
        }
        Navigator.pop(tester.element(preview));
        await tester.pumpAndSettle();
        expect(gateway.current.positionSample, resumeAt);
        expect(gateway.current.isPlaying, width == 390);
        expect(gateway.current.anchorType, 'session');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        final tab = find.byKey(const Key('detail-fulltext-tab'));
        final detailList = find
            .descendant(
              of: find.byKey(const Key('product-session-detail')),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(tab, -160, scrollable: detailList);
        await Scrollable.ensureVisible(tester.element(tab), alignment: 0.4);
        await tester.pumpAndSettle();
        await tester.tap(tab);
        await tester.pumpAndSettle();
        final reading = tester.widget<VirtualFullText>(
          find.byType(VirtualFullText),
        );
        expect(reading.speakerLabels.values.whereType<String>(), [
          '主持人',
          '林老师',
        ]);
        expect(reading.text.contains('主持人'), isFalse);
        expect(reading.text.contains(items.last.text), isTrue);
        await tester.scrollUntilVisible(
          find.text(items.last.text),
          120,
          scrollable: find
              .descendant(
                of: find.byType(VirtualFullText),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('林老师').hitTestable(), findsOneWidget);
        if (speakerOutput != null) {
          await saveAcceptanceFrame(tester, speakerOutput, width, 'reader');
        }
        final readerPosition = reading.controller.offset;
        await tapDetailMenuAction(tester, const Key('detail-review-speakers'));
        final selector = find.byKey(const Key('review-speaker-selector'));
        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.text('林老师').last);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('speaker-name-input')))
              .controller!
              .text,
          '林老师',
        );
        if (speakerOutput != null) {
          await saveAcceptanceFrame(
            tester,
            speakerOutput,
            width,
            'reader-editor',
          );
        }
        await tester.tap(find.byTooltip(l10n.close));
        await tester.pumpAndSettle();
        expect(reading.controller.offset, closeTo(readerPosition, 1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'speaker names and merges update the timeline and can be undone',
    (tester) async {
      final experience = FakeSessionExperienceGateway();
      experience.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: experience.speakerDocument(
          sessionId: 'session_2',
          requestedSpeakerCount: 3,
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
      await tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
      await tester.ensureVisible(find.byKey(const Key('edit-speaker_1')));
      await tester.tap(find.byKey(const Key('edit-speaker_1')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('save-speaker-name')))
            .onPressed,
        isNull,
      );
      const speakerName = '小林';
      await tester.enterText(
        find.byKey(const Key('speaker-name-input')),
        speakerName,
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('save-speaker-name')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('speaker-name-input')), findsNothing);
      expect(
        experience.speakerSnapshot.document!.displayName('speaker_1'),
        speakerName,
      );
      expect(find.text(speakerName), findsWidgets);

      await tester.ensureVisible(find.byKey(const Key('edit-speaker_3')));
      await tester.tap(find.byKey(const Key('edit-speaker_3')));
      await tester.pumpAndSettle();
      final expand = find.byKey(const Key('expand-speaker-merge'));
      await tester.ensureVisible(expand);
      await tester.tap(expand);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('speaker-merge-target')));
      await tester.tap(find.byKey(const Key('speaker-merge-target')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(speakerName).last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('merge-speakers')));
      await tester.tap(find.byKey(const Key('merge-speakers')));
      await tester.pumpAndSettle();
      expect(experience.speakerSnapshot.document!.speakerCount, 2);
      expect(find.byKey(const Key('edit-speaker_3')), findsNothing);
      expect(find.text('说话人分析 · 2 人'), findsOneWidget);
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('speaker-result-actions'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('speaker-result-actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('undo-speaker-edit')));
      await tester.pumpAndSettle();
      expect(experience.speakerSnapshot.document!.speakerCount, 3);
      expect(
        experience.speakerSnapshot.document!.displayName('speaker_1'),
        speakerName,
      );
      expect(find.byKey(const Key('edit-speaker_3')), findsOneWidget);

      await tester.tap(find.byKey(const Key('correct-speaker-count')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('speaker-rebuild-replaces-edits')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('speaker analysis can use a known speaker count', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final experience = FakeSessionExperienceGateway(
      timeline: List.generate(
        40,
        (index) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'speaker_entry_$index',
          'sampleOffset': index * 32000,
          'endSample': (index + 1) * 32000,
          'text': '第 $index 段访谈内容。',
        }),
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
    await tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
    final analyze = find.byKey(const Key('analyze-speakers'));
    // The analysis tools are reachable from the menu regardless of list length.
    expect(analyze.hitTestable(), findsOneWidget);
    await tester.tap(analyze);
    await tester.pumpAndSettle();

    expect(find.text('说话人分析'), findsWidgets);
    final confirm = find.byKey(const Key('confirm-speaker-analysis'));
    expect(confirm.hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('speaker-count-selector')));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(844, 390);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(confirm.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(390, 844);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('speaker-count-2')).last);
    await tester.pumpAndSettle();
    expect(confirm.hitTestable(), findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(experience.lastRequestedSpeakerCount, 2);
    expect(experience.speakerAnalysisCount, 1);
    await tester.pumpAndSettle();
    expect(find.text('说话人分析 · 2 人'), findsOneWidget);
    expect(find.text('本地分析 · 已指定 2 人'), findsOneWidget);
  });

  testWidgets('re-entered detail reconnects to running speaker analysis', (
    tester,
  ) async {
    final analysis = Completer<SpeakerDiarizationDocument>();
    final experience = FakeSessionExperienceGateway(
      speakerSnapshot: const SpeakerDiarizationSnapshot.processing(
        requestedSpeakerCount: 2,
      ),
      speakerAnalysisFuture: analysis.future,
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byKey(const Key('product-session-actions')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const Key('detail-speaker-analysis')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(experience.speakerAnalysisCount, 1);
    expect(experience.lastRequestedSpeakerCount, 2);
    expect(find.text('正在按 2 人分析，离开页面后仍会继续。'), findsOneWidget);
    experience.speakerSnapshot = const SpeakerDiarizationSnapshot.processing(
      requestedSpeakerCount: 2,
      progressMessage: '正在处理第 2/19 段 · 25% · 已用时 2:30',
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.textContaining('正在处理第 2/19 段'), findsOneWidget);
    expect(find.textContaining('关闭 App 会中断'), findsOneWidget);
    expect(experience.speakerAnalysisCount, 1);

    analysis.complete(
      SpeakerDiarizationDocument(
        sessionId: 'session_2',
        modelId: speakerDiarizationModelId,
        sourceAudioSamples: 2_000_000,
        sampleRate: 16000,
        sourceChunkFingerprint: 'sha256:test',
        createdAt: '2026-09-07T00:00:00Z',
        segments: const [
          SpeakerDiarizationSegment(
            speakerId: 'speaker_1',
            startSample: 0,
            endSample: 1_000_000,
          ),
          SpeakerDiarizationSegment(
            speakerId: 'speaker_2',
            startSample: 1_000_000,
            endSample: 2_000_000,
          ),
        ],
        processingMs: 10,
        realTimeFactor: 0.1,
        peakRssBytes: 1,
        windowCount: 1,
        requestedSpeakerCount: 2,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('说话人分析 · 2 人'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
}
