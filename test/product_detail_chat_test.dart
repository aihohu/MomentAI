import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/widgets/ai_answer_sources.dart';
import 'package:momentai/product/widgets/product_timeline_card.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/ai.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

void main() {
  testWidgets(
    '25 sources retain their index, same-name recordings and expansion across a visit',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final run = AiRun(
        id: 'many',
        kind: AiRunKind.chat,
        status: AiRunStatus.complete,
        question: '理由',
        text: '依据',
        sourceFingerprint: 'sample',
        textLayer: '转写',
        hasGaps: false,
        model: 'sample',
        endpoint: 'https://example.invalid',
        createdAt: DateTime(2026),
        citations: [
          for (var i = 0; i < 25; i++)
            AiCitation.fromSegment(
              i == 24
                  ? 'missing'
                  : i.isOdd
                  ? 'a'
                  : 'b',
              '访谈',
              AiSourceSegment(
                segmentId: 's$i',
                startSample: i * 16000,
                text: '原话 $i',
              ),
            ),
        ],
      );
      AiCitation? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => SingleChildScrollView(
                child: AiAnswerSources(
                  run: run,
                  currentTitle: (id) => id == 'missing' ? null : '访谈',
                  onOpen: (id, citation) async {
                    opened = citation;
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute(builder: (_) => const Scaffold()),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder byIndex(int i) => find.byKey(ValueKey('ai-citation-many-$i'));
      expect(byIndex(2), findsOneWidget);
      expect(byIndex(3), findsNothing);
      expect(find.text('访谈 · 1'), findsOneWidget);
      expect(find.text('访谈 · 2'), findsOneWidget);
      expect(find.text(l10n.citationRecordingMissing), findsOneWidget);
      await tester.tap(find.textContaining('(25)'));
      await tester.pumpAndSettle();
      expect(byIndex(24), findsOneWidget);
      await tester.ensureVisible(byIndex(23));
      await tester.pumpAndSettle();
      await tester.tap(byIndex(23));
      await tester.pumpAndSettle();
      expect(opened?.segmentId, 's23');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(byIndex(23).hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text(l10n.fewerSources));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.fewerSources));
      await tester.pumpAndSettle();
      expect(byIndex(3), findsNothing);
    },
  );
  final citationOutput =
      Platform.environment['MOMENT_CITATION_ACCEPTANCE_OUTPUT'];
  if (citationOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  for (final width in [390, 320]) {
    testWidgets(
      'opens the third AI citation and restores the answer at ${width}px',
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
        final experience = FakeSessionExperienceGateway(
          playbackDurationMs: 136000,
          timeline: interviewTimeline(),
        );
        final repository = FakeSessionRepository(
          initialItems: [
            sessionSummary(
              id: 'session_2',
              title: '周五产品访谈',
              startedAt: DateTime(2026, 11, 27),
              durationMs: 136000,
            ),
          ],
        );
        final store = ShellAiDocument();
        final answers = [
          ('这次访谈从哪里开始？', '先回听开头，受访者说「我们先从第一次录音说起」。'),
          ('模型名称哪里让人犹豫？', '受访者说「有人记得服务商，有人只记得自己给它起的名字」。'),
          ('白板照片用来核对什么？', '照片记录了讨论中的草图。受访者说「我们拍下白板，准备回听这段话时再对照当时的草图」。'),
          ('网络中断时最想知道什么？', '先确认声音是否已经保存，再看缺失的文字。'),
          ('下一轮准备怎么做？', '邀请第一次使用的人，从开始录音走到回听。'),
          ('回听时应该先看哪里？', '先看标过重点和留下随想的位置，再听相邻的发言。'),
        ];
        final service = AiServiceProfile(
          id: 'test',
          name: '测试服务',
          apiKind: AiApiKind.openAiCompatible,
          baseUrl: 'https://example.test/v1',
          models: [AiModelProfile(id: 'one', name: '访谈助手', modelId: 'sample')],
        );
        final credentials = ShellCredentials(
          AiCredentialCatalog(
            services: [AiServiceCredentials(service, 'test-key')],
            defaultChatModelId: 'one',
            defaultChatServiceId: 'test',
          ),
        );
        final services = AiServices(
          credentials: credentials,
          provider: InterviewAiProvider(answers.map((e) => e.$2).iterator),
          documentStore: (_) => ShellAiDocument(),
          chatDocumentStore: store,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              repository,
              FakeCaptureGateway(),
              experience: experience,
              aiServices: services,
              theme: citationOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String key) async {
          await tester.tap(find.byKey(ValueKey(key)));
          await tester.pumpAndSettle();
        }

        await tap('tab-ai');
        await tap('ai-hub-attach');
        await tap('ai-scope-session_2');
        await tap('ai-scope-apply');
        final input = find.byKey(const Key('ai-hub-input'));
        for (final entry in answers) {
          await tester.enterText(input, entry.$1);
          await tester.pump();
          await tap('ai-hub-send');
          expect(find.byKey(const Key('ai-hub-confirm')), findsNothing);
          expect(store.last!.runs.last.text, entry.$2);
        }
        const followUpDraft = '回听后继续';
        await tester.enterText(input, followUpDraft);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        final citationKey = ValueKey('ai-citation-${store.last!.runs[2].id}-0');
        final citation = find.byKey(citationKey);
        final list = find.byKey(const Key('ai-hub-messages'));
        final scrollable = find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first;
        await tester.scrollUntilVisible(citation, -120, scrollable: scrollable);
        await Scrollable.ensureVisible(tester.element(citation), alignment: .5);
        await tester.pumpAndSettle();
        final before = tester.getTopLeft(citation).dy;
        final position = tester
            .state<ScrollableState>(scrollable)
            .position
            .pixels;
        expect(position, greaterThan(0));
        if (citationOutput != null) {
          await saveAcceptanceFrame(tester, citationOutput, width, 'chat');
        }
        await tester.tap(citation);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
        final paragraph = find.byKey(
          const ValueKey('product-timeline-speech_18'),
        );
        expect(paragraph.hitTestable(), findsOneWidget);
        expect(find.text(l10n.citedPassage), findsOneWidget);
        expect(experience.current.isPlaying, isFalse);
        expect(find.textContaining('00:18'), findsWidgets);
        if (citationOutput != null) {
          await saveAcceptanceFrame(tester, citationOutput, width, 'source');
        }
        await tap('product-playback-toggle');
        expect(experience.lastPlaybackSample, 18 * 16000);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(citation.hitTestable(), findsOneWidget);
        expect(tester.getTopLeft(citation).dy, closeTo(before, 1));
        expect(
          tester.state<ScrollableState>(scrollable).position.pixels,
          closeTo(position, 1),
        );
        expect(tester.widget<TextField>(input).controller!.text, followUpDraft);
        expect(store.last!.conversations.single.recordIds, ['session_2']);
        expect(store.last!.runs, hasLength(6));
        final focus = FocusManager.instance.primaryFocus?.context;
        expect(focus, isNotNull);
        final focusedKeys = <Key?>[focus!.widget.key];
        focus.visitAncestorElements((el) {
          focusedKeys.add(el.widget.key);
          return true;
        });
        expect(focusedKeys, contains(citationKey));
        if (citationOutput != null) {
          await saveAcceptanceFrame(tester, citationOutput, width, 'return');
          debugPrint(
            'Citation return (${width}px): scroll $position -> ${tester.state<ScrollableState>(scrollable).position.pixels}; button top $before -> ${tester.getTopLeft(citation).dy}',
          );
        }
        experience.timelineItems.removeWhere(
          (item) => item.playbackId == 'speech_18',
        );
        await tester.tap(citation);
        await tester.pumpAndSettle();
        expect(find.text(l10n.citationSourceChanged), findsOneWidget);
        expect(find.text(l10n.citedPassage), findsNothing);
        expect(store.last!.runs[2].text, answers[2].$2);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(citation.hitTestable(), findsOneWidget);
        expect(tester.widget<TextField>(input).controller!.text, followUpDraft);
        expect(tester.getTopLeft(citation).dy, closeTo(before, 1));
        final olderAnswer = find.byKey(ValueKey(store.last!.runs[2].id));
        expect(
          find.descendant(
            of: olderAnswer,
            matching: find.text(l10n.previousTranscriptAnswer),
          ),
          findsOneWidget,
        );
        if (citationOutput != null) {
          await saveAcceptanceFrame(
            tester,
            citationOutput,
            width,
            'source-updated',
          );
          if (width == 320) {
            final notice = find.descendant(
              of: olderAnswer,
              matching: find.text(l10n.previousTranscriptAnswer),
            );
            await Scrollable.ensureVisible(
              tester.element(notice),
              alignment: .15,
            );
            await tester.pumpAndSettle();
            await saveAcceptanceFrame(tester, citationOutput, width, 'notice');
          }
        }
        if (width == 390) {
          await tester.tap(citation);
          await tester.pumpAndSettle();
          await tapDetailMenuAction(
            tester,
            const Key('delete-product-session'),
          );
          await tap('confirm-product-delete');
          expect(repository.deleteCount, 1);
          expect(store.last!.runs[2].text, answers[2].$2);
          expect(
            find.descendant(
              of: citation,
              matching: find.textContaining(l10n.citationRecordingMissing),
            ),
            findsOneWidget,
          );
          expect(
            tester
                .widget<TextButton>(
                  find.descendant(
                    of: citation,
                    matching: find.byType(TextButton),
                  ),
                )
                .onPressed,
            isNull,
          );
          if (citationOutput != null) {
            await saveAcceptanceFrame(tester, citationOutput, width, 'deleted');
          }
        }
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'reopens a saved citation beyond the first fifty imported segments',
    (tester) async {
      const target = 72, step = 48000, start = target * step + 17;
      const words = '请记住这次回听的准确位置。';
      final segments = List.generate(
        80,
        (i) => {
          'startSample': i * step + 17,
          'endSample': (i + 1) * step,
          'text': i == target ? words : '访谈第$i段',
        },
      );
      final experience = FakeSessionExperienceGateway(
        timeline: [],
        playbackDurationMs: 240000,
        refinementSnapshot: FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.ready,
          document: RefinedFullTextDocument.fromMap({
            'sessionId': 'interview',
            'sourceAudioSamples': 80 * step,
            'sampleRate': 16000,
            'fullText': segments.map((s) => s['text']).join('\n'),
            'composerVersion': refinedTimelineComposerVersion,
            'sourceTimelineFingerprint': sourceTimelineFingerprint([]),
            'segments': segments,
          }),
        ),
      );
      final now = DateTime(2026, 11, 27);
      const id = 'post-$start-$target';
      final citation = AiCitation.fromSegment(
        'interview',
        '导入访谈',
        const AiSourceSegment(segmentId: id, startSample: start, text: words),
      );
      final run = AiRun(
        id: 'answer',
        kind: AiRunKind.chat,
        status: AiRunStatus.complete,
        question: '最后约定了什么？',
        text: '原文是「$words」',
        sourceFingerprint: 'version',
        textLayer: '录后转写',
        hasGaps: false,
        model: 'sample',
        endpoint: 'https://example.test/v1',
        createdAt: now,
        conversationId: 'saved',
        citations: [citation],
      );
      final saved = AiDocument(
        aiChatWorkspaceId,
        [run],
        conversations: [
          AiConversation(
            id: 'saved',
            title: '访谈回听',
            createdAt: now,
            updatedAt: now,
            records: {'interview': '导入访谈'},
          ),
        ],
      );
      final store = ShellAiDocument()
        ..last = AiDocument.fromMap(saved.toMap(), aiChatWorkspaceId);
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(
            initialItems: [
              sessionSummary(
                id: 'interview',
                title: '导入访谈',
                startedAt: now,
                durationMs: 240000,
              ),
            ],
          ),
          FakeCaptureGateway(),
          experience: experience,
          aiServices: AiServices(
            credentials: ShellCredentials(),
            provider: UnusedProvider(),
            documentStore: (_) => ShellAiDocument(),
            chatDocumentStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final key in [
        'tab-ai',
        'ai-hub-history',
        'ai-history-saved',
        'ai-citation-answer-0',
      ]) {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }
      expect(find.text(l10n.citedPassage), findsOneWidget);
      final card = find.byKey(const ValueKey('product-timeline-$id'));
      expect(card.hitTestable(), findsOneWidget);
      expect(experience.current.isPlaying, isFalse);
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      expect(experience.lastPlaybackSample, start);
      expect(experience.current.isPlaying, isTrue);
      final row = find.ancestor(
        of: card,
        matching: find.byType(ProductTimelineRow),
      );
      expect(tester.widget<ProductTimelineRow>(row).selected, isTrue);
      experience.emitPlaybackPosition(79 * step + 100);
      await tester.pumpAndSettle();
      final selected = tester
          .widgetList<ProductTimelineRow>(find.byType(ProductTimelineRow))
          .where((row) => row.selected);
      // The reader groups adjacent transcript windows into a single turn.
      expect(selected.single.displayText, contains('访谈第79段'));

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'detail chat preserves search, scope and the ordinary tab draft',
    (tester) async {
      final store = ShellAiDocument();
      final services = AiServices(
        credentials: ShellCredentials(),
        provider: UnusedProvider(),
        documentStore: (_) => ShellAiDocument(),
        chatDocumentStore: store,
      );
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          aiServices: services,
        ),
      );
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('ai-hub-input'));
      final aiTab = find.byKey(const Key('tab-ai'));
      await tester.tap(aiTab);
      await tester.pumpAndSettle();
      const ordinaryDraft = '普通对话的草稿';
      await tester.enterText(input, ordinaryDraft);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text('首页').last);
      await tester.pumpAndSettle();
      final search = find.byKey(const Key('records-search-field'));
      const recordTitle = '现场访谈';
      await tester.enterText(search, recordTitle);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search-session-session_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-session-ai')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai-attached-session_2')), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      const recordDraft = '针对这次访谈';
      await tester.enterText(input, recordDraft);
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        store.last!.conversations
            .singleWhere((c) => c.draft == recordDraft)
            .records
            .keys,
        ['session_2'],
      );
      await tester.tap(find.byTooltip(l10n.aiHubBackToRecording));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, recordTitle);
      await tester.tap(aiTab);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, ordinaryDraft);
      expect(find.byTooltip(l10n.aiHubAttach), findsOneWidget);
      expect(
        store.last!.conversations
            .singleWhere((c) => c.draft == ordinaryDraft)
            .records,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
