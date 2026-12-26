import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/core/asr/gap_repair.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/widgets/searchable_full_text.dart';
import 'package:momentai/product/widgets/virtual_full_text.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

void main() {
  final gapOutput = Platform.environment['MOMENT_GAP_ACCEPTANCE_OUTPUT'];
  if (gapOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  testWidgets('legacy full text does not certify a live gap as filled', (
    tester,
  ) async {
    final experience = FakeSessionExperienceGateway(
      refinementSnapshot: FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument.fromMap({
          'sessionId': 'archived',
          'modelId': senseVoiceFullTextModelId,
          'sourceAudioSamples': 320000,
          'fullText': '原来已有的本机全文。',
        }),
      ),
    );
    final repository = FakeSessionRepository(
      initialItems: [
        for (final id in ['archived', 'other'])
          sessionSummary(
            id: id,
            title: id,
            startedAt: DateTime(2026, 9, 20),
            durationMs: 20000,
            hasTranscriptionGaps: true,
          ),
      ],
    );
    await tester.pumpWidget(
      productTestApp(repository, FakeCaptureGateway(), experience: experience),
    );
    await tester.pumpAndSettle();
    for (final row in [
      ('archived', l10n.homeGapWithLocalText),
      ('other', l10n.homeRealtimeTextGap),
    ]) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey('product-session-${row.$1}')),
          matching: find.text(row.$2),
        ),
        findsOneWidget,
      );
    }
    expect(experience.manualRefinementCount, 0);
  });

  testWidgets(
    'complete Bailian text opens directly with manual retranscription in more',
    (tester) async {
      final experience = FakeSessionExperienceGateway(
        timeline: [
          TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 's1',
            'source': 'bailian',
            'isFinal': true,
            'text': '访谈已经结束。',
            'sampleOffset': 0,
            'endSample': 16000,
          }),
        ],
      );
      final repository = FakeSessionRepository(
        initialItems: [
          sessionSummary(
            id: 'cloud',
            title: '访谈',
            startedAt: DateTime(2026, 9, 20),
            durationMs: 1000,
            transcriptCount: 1,
          ),
        ],
      );
      await tester.pumpWidget(
        productTestApp(
          repository,
          FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-cloud')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SearchableFullText>(find.byType(SearchableFullText)).text,
        '访谈已经结束。',
      );
      expect(find.byKey(const Key('fulltext-refine-action')), findsNothing);
      await tapDetailMenuAction(tester, const Key('detail-refine-fulltext'));
      expect(find.text(l10n.transcribeRecordingAgain), findsOneWidget);
      expect(experience.manualRefinementCount, 0);
    },
  );

  testWidgets(
    'saved long recording requires confirmation before manual refinement and disables repeats',
    (tester) async {
      final experience = FakeSessionExperienceGateway()
        ..manualRefinementGate = Completer<void>();
      final repository = FakeSessionRepository(
        initialItems: [
          sessionSummary(
            id: 'long',
            title: 'Long imported recording',
            startedAt: DateTime(2026, 9, 20),
            durationMs: 11137200,
          ),
        ],
      );
      await tester.pumpWidget(
        productTestApp(
          repository,
          FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-long')));
      await tester.pumpAndSettle();
      await tapDetailMenuAction(tester, const Key('detail-refine-fulltext'));
      expect(
        find.text(
          '${l10n.manualRefinementExplanation}\n\n${l10n.manualRefinementLongRecording}',
        ),
        findsOneWidget,
      );
      expect(experience.manualRefinementCount, 0);
      await tester.tap(find.text(l10n.cancel).last);
      await tester.pumpAndSettle();
      expect(experience.manualRefinementCount, 0);
      await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('fulltext-refine-action')),
      );
      await tester.tap(find.byKey(const Key('fulltext-refine-action')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-fulltext-refinement')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(experience.manualRefinementCount, 1);
      expect(experience.lastRefinementForce, isFalse);
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('fulltext-refine-action')))
            .onPressed,
        isNull,
      );
      expect(
        find.byKey(const Key('transcript-processing-banner')),
        findsOneWidget,
      );
      experience.manualRefinementGate!.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('transcript-processing-banner')),
        findsNothing,
      );
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('fulltext-refine-action')))
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [402, 320]) {
    testWidgets(
      'automatic gap activity syncs home, timeline and playback at $width',
      (tester) async {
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
        const start = 2183200, end = 2353408, id = 'interview';
        final date = DateTime(2026, 11, 27, 9, 59);
        final gap = TimelineItem.fromMap({
          'type': 'bailian_transcription_gap',
          'sampleOffset': start,
          'payload': {'fromSample': start, 'toSample': end},
        });
        final before = TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'first',
          'source': 'bailian',
          'isFinal': true,
          'sampleOffset': 2005280,
          'endSample': start,
          'text': '先核对访谈中的配置。',
        });
        final after = TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'last',
          'source': 'bailian',
          'isFinal': true,
          'sampleOffset': 2360448,
          'endSample': 2539648,
          'text': '周五再确认。',
        });
        final experience = _GapRepairExperience([before, gap, after]);
        final sessions = FakeSessionRepository(
          initialItems: [
            sessionSummary(
              id: id,
              title: '周五产品访谈',
              durationMs: 1711997,
              startedAt: date,
              hasTranscriptionGaps: true,
            ),
          ],
        );
        final theme = buildProductTheme(
          brightness: width == 320 ? Brightness.dark : Brightness.light,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              sessions,
              FakeCaptureGateway(),
              experience: experience,
              theme: gapOutput == null ? theme : acceptanceTheme(theme),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.homeRealtimeTextGap), findsOneWidget);
        final run = PostTranscriptionRun.forGap(PostLanguage.auto, start, end)
          ..progress = 0.5;
        final job = experience.refineFullText(
          sessionId: id,
          directory: '/tmp/$id',
          run: run,
        );
        experience.phaseOverride = TranscriptionPhase.refining;
        experience.gapActivity.start(id);
        await tester.pumpAndSettle();
        expect(find.text(l10n.homeRepairingText), findsOneWidget);
        expect(find.text(l10n.homeRealtimeTextGap), findsNothing);
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'home-auto');
        }
        await tester.tap(
          find.byKey(const ValueKey('product-session-interview')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(l10n.gapTranscribing));
        await tester.pumpAndSettle();
        expect(find.text(l10n.transcriptProcessingRefining), findsNothing);
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'auto-repair');
        }
        sessions.items[0] = sessionSummary(
          id: id,
          title: '周五产品访谈',
          durationMs: 1711997,
          startedAt: date,
        );
        experience.completion.complete();
        await job;
        experience.phaseOverride = TranscriptionPhase.idle;
        experience.gapActivity.finish();
        await tester.pumpAndSettle();
        expect(find.text(l10n.gapTranscribing), findsNothing);
        final repaired = find.text('下周一起核对记录。');
        await tester.ensureVisible(repaired);
        await tester.pumpAndSettle();
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'auto-done');
        }
        await tester.tap(repaired);
        await tester.pumpAndSettle();
        expect(experience.lastPlaybackSample, start);
        await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('fulltext-refine-action')), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('product-session-interview')),
          findsOneWidget,
        );
        expect(find.text(l10n.homeRepairingText), findsNothing);
        expect(find.text(l10n.homeRealtimeTextGap), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final width in [390, 320]) {
    testWidgets(
      'repair just one cloud gap from the timeline at ${width}px',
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
        const start = 123 * 16000;
        const end = 130 * 16000;
        final gap = TimelineItem.fromMap({
          'kind': 'event',
          'type': 'bailian_transcription_gap',
          'sequence': 8,
          'sampleOffset': start,
          'payload': {'fromSample': start, 'toSample': end},
        });
        final experience = _GapRepairExperience([
          if (width == 390)
            TimelineItem.fromMap({
              'kind': 'transcript',
              'segmentId': 'before',
              'sampleOffset': 110 * 16000,
              'endSample': 120 * 16000,
              'text': '先核对访谈中的配置。',
            }),
          gap,
        ]);
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(
                initialItems: [
                  sessionSummary(
                    id: 'session_2',
                    title: '周五产品访谈',
                    durationMs: 136000,
                    startedAt: DateTime(2026, 11, 27),
                  ),
                ],
              ),
              FakeCaptureGateway(),
              experience: experience,
              theme: gapOutput == null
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
        final fill = find.byKey(ValueKey('fill-gap-${gap.playbackId}'));
        await tester.scrollUntilVisible(
          fill,
          170,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('product-session-detail')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.ensureVisible(fill);
        await tester.pumpAndSettle();
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'gap');
        }
        await tester.tap(fill);
        await tester.pumpAndSettle();
        expect(find.text(l10n.fillTranscriptGapHint), findsOneWidget);
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'confirm');
        }
        await tester.tap(find.text(l10n.cancel).last);
        await tester.pumpAndSettle();
        expect(experience.requests, isEmpty);
        await tester.tap(fill);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm-gap-repair')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(experience.requests.single.gap, (start: start, end: end));
        final cancel = find.text(l10n.cancelPostTranscription);
        await tester.ensureVisible(cancel);
        await tester.tap(cancel);
        experience.completion.complete();
        await tester.pumpAndSettle();
        expect(experience.requests.single.cancelled, isTrue);
        await tester.ensureVisible(fill);
        await tester.tap(fill);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm-gap-repair')));
        await tester.pump();
        experience.completion.complete();
        await tester.pumpAndSettle();
        expect(fill, findsNothing);
        final restored = find.text('下周一起核对记录。');
        await tester.ensureVisible(restored);
        await tester.pumpAndSettle();
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'filled');
        }
        await tester.tap(restored);
        await tester.pumpAndSettle();
        expect(experience.lastPlaybackSample, start);
        expect(experience.requests.length, 2);
        final fullText = find.byKey(const Key('detail-fulltext-tab'));
        await tester.ensureVisible(fullText);
        await tester.tap(fullText);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('下周一起核对记录。', findRichText: true),
          findsWidgets,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final language in ['zh', 'en']) {
    testWidgets(
      'one stable processing notice across stages and tabs ($language)',
      (tester) async {
        setApplicationLanguage(language);
        addTearDown(() => setApplicationLanguage('zh'));
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        tester.platformDispatcher.textScaleFactorTestValue = 1.8;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final experience = FakeSessionExperienceGateway(
          transcriptionFinishing: true,
        );
        await tester.pumpWidget(
          productTestApp(
            FakeSessionRepository(),
            FakeCaptureGateway(),
            experience: experience,
          ),
        );
        await tester.pumpAndSettle();
        // Enter from the saved-record list, without the just-recorded hint.
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('product-session-session_2')),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        final notice = find.byKey(const Key('transcript-processing-banner'));
        expect(notice, findsOneWidget);
        expect(
          find.text(l10n.transcriptProcessingTranscribing),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('timeline-text-layer-status')),
          findsNothing,
        );
        final size = tester.getSize(notice);
        for (final phase in [
          TranscriptionPhase.waitingForRefinement,
          TranscriptionPhase.refining,
        ]) {
          experience.phaseOverride = phase;
          await tester.pump(const Duration(seconds: 2));
          await tester.pump();
          expect(tester.getSize(notice), size);
          expect(
            find.text(
              phase == TranscriptionPhase.refining
                  ? l10n.transcriptProcessingRefining
                  : l10n.transcriptProcessingWaiting,
            ),
            findsOneWidget,
          );
        }
        await tester.ensureVisible(
          find.byKey(const Key('detail-fulltext-tab')),
        );
        await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
        await tester.pump();
        expect(notice, findsOneWidget);
        expect(
          find.byKey(const Key('full-text-refining-banner')),
          findsNothing,
        );
        expect(find.text(l10n.transcriptProcessingRefining), findsOneWidget);
        experience.phaseOverride = TranscriptionPhase.idle;
        experience.transcriptionFinishing = false;
        experience.refinementSnapshot = const FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.failed,
        );
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.text(l10n.transcriptProcessingFailed), findsOneWidget);
        expect(
          find.byKey(const Key('full-text-refinement-failed')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: notice,
            matching: find.byType(CircularProgressIndicator),
          ),
          findsNothing,
        );
        expect(tester.getSize(notice), size);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('direct details show live text while SenseVoice finishes', (
    tester,
  ) async {
    final refinement = Completer<FullTextRefinementSnapshot>();
    final timeline = FakeSessionExperienceGateway().timelineItems;
    final sources = refinementTimelineSources(timeline);
    final experience = FakeSessionExperienceGateway(
      timeline: timeline,
      refinementFuture: refinement.future,
      transcriptionFinishing: true,
    );
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();

    await startProductCapture(tester);
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(find.text('正在转写，已有内容可先查看'), findsOneWidget);
    final detailList = find.descendant(
      of: find.byKey(const Key('product-session-detail')),
      matching: find.byType(ListView),
    );
    final liveText = find.text('这是一条产品转写。');
    await tester.ensureVisible(liveText);
    expect(liveText.hitTestable(), findsOneWidget);

    experience.transcriptionFinishing = false;
    refinement.complete(
      FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument(
          sessionId: 'session_active',
          modelId: senseVoiceFullTextModelId,
          fullText: '这是一条停止后自动完成的精修文字。',
          sourceAudioSamples: 2_000_000,
          sampleRate: 16000,
          createdAt: DateTime.utc(2026, 8, 30),
          segments: const [],
          initializationMs: 1,
          decodeMs: 10,
          realTimeFactor: 0.1,
          peakRssBytes: 1,
          sourceTimelineFingerprint: sourceTimelineFingerprint(sources),
          composerVersion: refinedTimelineComposerVersion,
          timelineProjection: const [
            RefinedTimelineSegment(
              segmentId: 'seg_product_1',
              startSample: 16000,
              endSample: 32000,
              refinedText: '这是一条停止后自动完成的精修文字。',
              fallback: false,
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    await tester.drag(detailList, const Offset(0, 1000));
    await tester.pumpAndSettle();
    expect(find.text('正在转写，已有内容可先查看'), findsNothing);
  });

  testWidgets('timeline defaults to refined text and switches to live source', (
    tester,
  ) async {
    final rawTimeline = FakeSessionExperienceGateway().timelineItems;
    final sources = refinementTimelineSources(rawTimeline);
    final experience = FakeSessionExperienceGateway(
      timeline: rawTimeline,
      refinementSnapshot: FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument(
          sessionId: 'session_2',
          modelId: senseVoiceFullTextModelId,
          fullText: '这是一条精修后的产品转写。',
          sourceAudioSamples: 2_000_000,
          sampleRate: 16000,
          createdAt: DateTime.utc(2026, 8, 30),
          segments: const [],
          initializationMs: 1,
          decodeMs: 10,
          realTimeFactor: 0.1,
          peakRssBytes: 1,
          sourceTimelineFingerprint: sourceTimelineFingerprint(sources),
          composerVersion: refinedTimelineComposerVersion,
          timelineProjection: const [
            RefinedTimelineSegment(
              segmentId: 'seg_product_1',
              startSample: 16000,
              endSample: 32000,
              refinedText: '这是一条精修后的产品转写。',
              fallback: false,
            ),
          ],
        ),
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

    expect(find.text('这是一条精修后的产品转写。'), findsOneWidget);
    expect(find.text('这是一条产品转写。'), findsNothing);
    expect(find.text('精修文字'), findsOneWidget);
    expect(find.text('SenseVoice · 精修后可按原时间回听'), findsOneWidget);

    await tester.tap(find.byKey(const Key('timeline-text-layer-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('timeline-text-layer-live')));
    await tester.pumpAndSettle();

    expect(find.text('实时原文'), findsOneWidget);
    expect(find.text('这是一条产品转写。'), findsOneWidget);
    expect(find.text('这是一条精修后的产品转写。'), findsNothing);
    expect(find.text('录音时的实时转写'), findsOneWidget);

    final detailList = find.descendant(
      of: find.byKey(const Key('product-session-detail')),
      matching: find.byType(ListView),
    );
    await tester.drag(detailList, const Offset(0, -180));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('product-timeline-seg_product_1')),
    );
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 16000);
    expect(experience.lastAnchorId, 'seg_product_1');
    expect(experience.lastAnchorType, 'transcript');

    await tester.drag(detailList, const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('timeline-text-layer-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('timeline-text-layer-refined')));
    await tester.pumpAndSettle();
    expect(find.text('这是一条精修后的产品转写。'), findsOneWidget);
  });

  for (final anchorIndex in [8, 38]) {
    testWidgets(
      'refinement completion preserves the visible source after regrouping: $anchorIndex',
      (tester) async {
        final refinementCompleter = Completer<FullTextRefinementSnapshot>();
        final timeline = List<TimelineItem>.generate(
          80,
          (index) => TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 'seg_scroll_$index',
            'sampleOffset': index * 16000,
            'endSample': (index + 1) * 16000,
            'startMs': index * 1000,
            'endMs': (index + 1) * 1000,
            'text': '第 ${index + 1} 段实时原文。',
          }),
        );
        final sources = refinementTimelineSources(timeline);
        final readySnapshot = FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.ready,
          document: RefinedFullTextDocument(
            sessionId: 'session_2',
            modelId: senseVoiceFullTextModelId,
            fullText: '滚动锚点精修全文。',
            sourceAudioSamples: 80 * 16000,
            sampleRate: 16000,
            createdAt: DateTime.utc(2026, 8, 30),
            segments: const [],
            initializationMs: 1,
            decodeMs: 10,
            realTimeFactor: 0.1,
            peakRssBytes: 1,
            sourceTimelineFingerprint: sourceTimelineFingerprint(sources),
            composerVersion: refinedTimelineComposerVersion,
            timelineProjection: List<RefinedTimelineSegment>.generate(
              80,
              (index) => RefinedTimelineSegment(
                segmentId: 'seg_scroll_$index',
                startSample: index * 16000,
                endSample: (index + 1) * 16000,
                refinedText: index < 8
                    ? '第 ${index + 1} 段精修文字，${'补充上下文，' * 12}'
                    : '第 ${index + 1} 段精修文字。',
                fallback: false,
              ),
            ),
          ),
        );
        final experience = FakeSessionExperienceGateway(
          timeline: timeline,
          refinementFuture: refinementCompleter.future,
        );
        await tester.pumpWidget(
          productTestApp(
            FakeSessionRepository(),
            FakeCaptureGateway(),
            experience: experience,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pumpAndSettle();

        final anchor = find.byKey(
          ValueKey('product-timeline-seg_scroll_$anchorIndex'),
        );
        await tester.scrollUntilVisible(anchor, 240);
        await tester.ensureVisible(anchor);
        await tester.pumpAndSettle();
        double glyphTop(String needle) {
          final paragraph = find
              .byType(RichText)
              .evaluate()
              .map((e) => e.renderObject)
              .whereType<RenderParagraph>()
              .singleWhere((r) => r.text.toPlainText().contains(needle));
          final start = paragraph.text.toPlainText().indexOf(needle);
          final box = paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: start, extentOffset: start + 1),
              )
              .first;
          return box.top + paragraph.localToGlobal(Offset.zero).dy;
        }

        final before = glyphTop('第 ${anchorIndex + 1} 段实时原文。');

        refinementCompleter.complete(readySnapshot);
        await tester.pumpAndSettle();

        final after = glyphTop('第 ${anchorIndex + 1} 段精修文字。');
        expect((after - before).abs(), lessThan(1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('shows SenseVoice refined paragraphs in the full-text view', (
    tester,
  ) async {
    final experience = FakeSessionExperienceGateway(
      refinementSnapshot: FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument(
          sessionId: 'session_2',
          modelId: senseVoiceFullTextModelId,
          fullText: '这是带标点的第一段。\n\nGood morning, MomentAI.',
          sourceAudioSamples: 2000000,
          sampleRate: 16000,
          createdAt: DateTime.utc(2026, 8, 28, 15),
          segments: const [],
          initializationMs: 2800,
          decodeMs: 7000,
          realTimeFactor: 0.07,
          peakRssBytes: 800000000,
        ),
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
    await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('refined-full-text-card')), findsOneWidget);
    expect(find.text('SenseVoice · 本地精修'), findsOneWidget);
    final reader = tester.widget<VirtualFullText>(find.byType(VirtualFullText));
    expect(reader.text, startsWith('这是带标点的第一段。\n\nGood morning, MomentAI.'));
    expect(reader.attachments, isNotEmpty);
    expect(reader.attachments.every((a) => a.unplaced), isTrue);
  });
}

class _GapRepairExperience extends FakeSessionExperienceGateway
    implements SessionGapProgress {
  @override
  final GapRepairActivity gapActivity = GapRepairActivity();

  _GapRepairExperience(List<TimelineItem> rows)
    : super(timeline: rows, playbackDurationMs: 136000);
  final requests = <PostTranscriptionRun>[];
  PostTranscriptionRun? currentRun;
  Completer<void> completion = Completer<void>();
  @override
  PostTranscriptionRun? postRun(String sessionId) => currentRun;
  @override
  Future<void> refineFullText({
    required String sessionId,
    required String directory,
    PostTranscriptionRun? run,
    bool forceRebuild = false,
  }) async {
    final job = currentRun = run!;
    requests.add(job);
    completion = Completer<void>();
    await completion.future;
    currentRun = null;
    job.checkCancelled();
    final gap = job.gap!;
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'event',
        'type': 'bailian_transcription_gap_filled',
        'sampleOffset': gap.start,
        'payload': {
          'fromSample': gap.start,
          'toSample': gap.end,
          'modelId': 'sensevoice',
          'segments': [
            {
              'startSample': gap.start,
              'endSample': gap.end,
              'text': '下周一起核对记录。',
            },
          ],
        },
      }),
    );
  }
}
