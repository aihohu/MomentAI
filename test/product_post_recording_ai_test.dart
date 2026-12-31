import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/session/recording_title_origins.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/app_coordinator.dart';
import 'package:momentai/product/post_recording_ai_preference.dart';
import 'package:momentai/product/product_formatters.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/recording_summary_text.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/ai.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

void main() {
  test('title origin survives reopening without storing a user name', () async {
    final dir = await Directory.systemTemp.createTemp('momentai-title-');
    addTearDown(() => dir.delete(recursive: true));
    RecordingTitleOrigins reopen() => RecordingTitleOrigins(persistent: true);
    expect(await reopen().read(dir.path), isNull);
    await reopen().remember(dir.path, '12月1日 08:19 的记录');
    expect(await reopen().read(dir.path), '12月1日 08:19 的记录');
    await reopen().remember(dir.path, null);
    expect(await reopen().read(dir.path), RecordingTitleOrigins.manual);
  });

  test(
    'only unambiguous topical titles are eligible for an automatic rename',
    () {
      RecordingSummaryText? parse(String name) => RecordingSummaryText.tryParse(
        '## 录音标题\n$name\n## 一句话结论\n周五只做内测。「还没定上线时间。」\n## 简短概览\n',
      );
      const original = '12月1日 08:19 的记录';
      for (final candidate in [
        original,
        '未命名录音',
        '未命名',
        'Untitled',
        '08:19 的录音',
        'Recording on Dec 1, 08:19',
        '……',
        '**$original**',
      ]) {
        expect(
          parse(candidate)!.validTitle(original),
          isNull,
          reason: candidate,
        );
      }
      final valid = parse('**项目_A 与项目_B**')!;
      expect(valid.validTitle(original), '项目_A 与项目_B');
      expect(valid.preview, '周五只做内测。');
      expect(valid.headline, contains('还没定上线时间'));
      expect(parse('两个标题\n## Recording title\nDuplicate'), isNull);
      expect(parse('标题\n## 未知栏目\n正文'), isNull);
    },
  );

  test(
    'the title captured before native startup survives a minute boundary',
    () async {
      final repo = FakeSessionRepository(initialItems: []);
      final capture = FakeCaptureGateway();
      final coordinator = AppCoordinator(
        captureGateway: capture,
        sessionRepository: repo,
        systemGateway: FakeProductSystemGateway(),
      );
      addTearDown(coordinator.dispose);
      final started = await coordinator.startRecording(null);
      final original = capture.startTitles.single;
      final record = sessionSummary(
        id: started.sessionId,
        title: original,
        startedAt: DateTime.now().add(const Duration(minutes: 1)),
        durationMs: 5000,
      );
      repo.items.add(record);
      await coordinator.applySummaryTitle(record, original, '发布安排');
      expect(repo.items.single.title, '发布安排');
    },
  );

  test(
    'a confirmed manual title stays protected even when it looks like a default',
    () async {
      final at = DateTime(2026, 10, 1, 10, 30);
      final original = defaultSessionTitle(at);
      final record = sessionSummary(
        id: 'note',
        title: original,
        startedAt: at,
        durationMs: 4500,
      );
      final repo = FakeSessionRepository(initialItems: [record]);
      final coordinator = AppCoordinator(
        captureGateway: FakeCaptureGateway(),
        sessionRepository: repo,
        systemGateway: FakeProductSystemGateway(),
      );
      addTearDown(coordinator.dispose);
      await coordinator.renameSession(record, original);
      await coordinator.applySummaryTitle(record, original, '自动标题');
      expect(repo.renameCount, 1);
      expect(repo.items.single.title, original);
    },
  );

  for (final sameDate in [false, true]) {
    test(
      'delayed summary respects edits during generation (same date: $sameDate)',
      () async {
        final at = DateTime(2026, 10, 1, 10, 30);
        final original = defaultSessionTitle(at);
        final record = sessionSummary(
          id: 'note',
          title: original,
          startedAt: at,
          durationMs: 4500,
        );
        final gate = Completer<void>();
        final repo = FakeSessionRepository(
          initialItems: [record],
          getSessionGate: gate,
        );
        final coordinator = AppCoordinator(
          captureGateway: FakeCaptureGateway(),
          sessionRepository: repo,
          systemGateway: FakeProductSystemGateway(),
        );
        addTearDown(coordinator.dispose);
        final result = coordinator.applySummaryTitle(record, original, '自动标题');
        await Future<void>.delayed(Duration.zero);
        final chosen = sameDate ? original : '人工选择';
        await coordinator.renameSession(record, chosen);
        gate.complete();
        await result;
        expect(repo.items.single.title, chosen);
        expect(repo.renameCount, 1);
      },
    );
  }

  for (final retry in [false, true]) {
    testWidgets(
      'first manual summary updates the date title once (write retry $retry)',
      (tester) async {
        final at = DateTime(2026, 10, 1, 10, 30);
        final original = defaultSessionTitle(
          at,
          strings: lookupAppLocalizations(const Locale('en')),
        );
        final repo = FakeSessionRepository(
          initialItems: [
            sessionSummary(
              id: 'note',
              title: original,
              startedAt: at,
              durationMs: 65000,
            ),
          ],
        );
        final store = _RetryDocument(retry);
        final provider = InterviewAiProvider(
          [
            '## 录音标题\n模型_A 与模型_B\n## 一句话结论\n名称不一致。\n## 简短概览\n',
            '## 录音标题\n再次生成的名称\n## 一句话结论\n名称仍不一致。',
          ].iterator,
        );
        await tester.pumpWidget(
          productTestApp(
            repo,
            FakeCaptureGateway(),
            experience: FakeSessionExperienceGateway(
              timeline: interviewTimeline(),
            ),
            aiServices: AiServices(
              credentials: ShellCredentials(_postRecordingCatalog('first')),
              provider: provider,
              documentStore: (_) => store,
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        await tap(find.byKey(const Key('product-session-note')));
        await tap(find.byKey(const Key('detail-ai-summary-tab')));
        await tap(find.byKey(const Key('ai-generate')));
        if (retry) {
          expect(repo.renameCount, 0);
          await tap(find.byKey(const Key('ai-retry-save')));
        }
        expect(repo.renameCount, 1);
        expect(repo.items.single.title, '模型_A 与模型_B');
        expect(find.byKey(const Key('ai-summary-structured')), findsOneWidget);
        expect(
          find.text(l10n.theRecordingTextOrSpeakersHaveChanged),
          findsNothing,
        );
        await tap(find.byTooltip(l10n.summaryActions));
        await tap(find.text(l10n.regenerate));
        await tap(find.byKey(const Key('ai-generate')));
        expect(store.last!.runs.last.status, AiRunStatus.complete);
        expect(store.last!.runs.length, 2);
        expect(repo.renameCount, 1);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('模型_A 与模型_B'), findsOneWidget);
        expect(find.text('名称仍不一致。'), findsOneWidget);
      },
    );
  }

  for (final automatic in [true, false]) {
    testWidgets(
      'suspect answer survives reopening without replacing the title or preview (automatic: $automatic)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = automatic
            ? const Size(402, 874)
            : const Size(320, 640);
        addTearDown(tester.view.reset);
        final at = DateTime.now();
        final original = automatic ? defaultSessionTitle(at) : '我的访谈笔记';
        final repo = FakeSessionRepository(
          initialItems: [
            sessionSummary(
              id: 'session_active',
              title: original,
              startedAt: at,
              durationMs: 136000,
            ),
          ],
        );
        const decision = '先确认配置流程，再讨论页面细节。';
        const quote = '「$decision」';
        final source =
            ('讨论访谈计划，先听同事的意见。' * 70).substring(0, 798 - decision.length) +
            decision;
        final prefix = automatic
            ? '## 录音标题\n错误的名称\n## 一句话结论\n错误的简介。\n## 关键要点\n- $quote\n'
            : '## Recording title\nWrong title\n## Key takeaway\nWrong preview.\n## Key points\n- $quote\n';
        final process = automatic
            ? '再读指令，重新审视文本。我需要重新分析提示词。'
            : 'Reread the instructions. Reexamine the transcript. I must analyze the prompt. ';
        final suspect = (prefix + process * 120).substring(0, 2518);
        const valid = '## 录音标题\n配置流程访谈\n## 一句话结论\n先确认配置流程。\n## 关键要点\n- $quote';
        final provider = _SummaryReplies([suspect, valid, suspect]);
        final store = _RetryDocument(!automatic, onStatus: AiRunStatus.failed);
        await tester.pumpWidget(
          productTestApp(
            repo,
            FakeCaptureGateway(),
            experience: FakeSessionExperienceGateway(
              timeline: [
                TimelineItem.fromMap({
                  'kind': 'transcript',
                  'segmentId': 'meeting',
                  'sampleOffset': 0,
                  'endSample': 136 * 16000,
                  'startMs': 0,
                  'endMs': 136000,
                  'text': source,
                }),
              ],
            ),
            postRecordingAiPreference: _MemoryPostAi()..automatic = automatic,
            aiServices: AiServices(
              credentials: ShellCredentials(_postRecordingCatalog('first')),
              provider: provider,
              documentStore: (_) => store,
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        Future<void> open() async {
          await tap(find.byKey(const Key('product-session-session_active')));
          await tap(find.byKey(const Key('detail-ai-summary-tab')));
        }

        Future<void> home() async {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }

        if (automatic) {
          await startProductCapture(tester);
          await tap(find.byKey(const Key('end-product-recording')));
          await tap(find.byKey(const Key('confirm-end-product-recording')));
        } else {
          await open();
          await tap(find.byKey(const Key('ai-generate')));
          await tap(find.byKey(const Key('ai-retry-save')));
        }
        expect(provider.lastInput, contains(source));
        final first = store.last!.runs.single;
        expect(first.status, AiRunStatus.failed);
        expect(first.error, AiRun.summaryReviewError);
        expect(first.citations, isEmpty);
        final restored = AiRun.fromMap(first.toMap());
        expect(restored.needsSummaryReview, isTrue);
        expect(restored.totalTokens, 2609);
        expect(restored.text, suspect);
        expect(latestRecordingSummary(store.last!), isNull);
        expect(repo.items.single.title, original);
        expect(repo.renameCount, 0);

        // An older completed summary with the same content must stay intact.
        final legacy = AiRun.fromMap({
          ...first.toMap(),
          'status': 'complete',
          'error': null,
        });
        expect(legacy.status, AiRunStatus.complete);
        expect(legacy.needsSummaryReview, isFalse);
        expect(legacy.text, suspect);
        final stalePreview = latestRecordingSummary(
          AiDocument('session_active', [legacy]),
        )!.preview;

        await home();
        expect(find.text(stalePreview), findsNothing);
        store.last = AiDocument('session_active', [restored]);
        await open();
        expect(find.text(l10n.summaryNeedsReview), findsOneWidget);
        final raw = find.byKey(const Key('summary-raw-response'));
        expect(raw, findsNothing);
        await tap(find.byKey(const Key('summary-original')));
        expect(tester.widget<SelectableText>(raw).data, suspect);
        await tap(find.byKey(const Key('summary-original')));
        await tap(find.byKey(const Key('summary-review-again')));
        expect(provider.calls, 1);
        await tap(find.byKey(const Key('ai-generate')));
        final accepted = store.last!.runs.last;
        expect(accepted.status, AiRunStatus.complete);
        expect(accepted.citations, isNotEmpty);
        expect(repo.items.single.title, automatic ? '配置流程访谈' : original);
        expect(repo.renameCount, automatic ? 1 : 0);
        await tap(find.byTooltip(l10n.summaryActions));
        await tap(find.text(l10n.regenerate));
        await tap(find.byKey(const Key('ai-generate')));
        expect(provider.calls, 3);
        expect(provider.lastInput, contains(source));
        expect(provider.lastInput, isNot(contains(process)));
        expect(store.last!.runs.last.needsSummaryReview, isTrue);
        expect(store.last!.runs.last.citations, isEmpty);
        expect(latestRecordingSummary(store.last!)!.preview, '先确认配置流程。');
        expect(repo.renameCount, automatic ? 1 : 0);
        await home();
        expect(find.text(automatic ? '配置流程访谈' : original), findsOneWidget);
        expect(find.text('先确认配置流程。'), findsOneWidget);
        expect(find.text(stalePreview), findsNothing);
      },
    );
  }

  final styleOutput = Platform.environment['MOMENT_VISUAL_REVIEW_OUTPUT'];
  final summaryOutput =
      Platform.environment['MOMENT_SUMMARY_ACCEPTANCE_OUTPUT'];
  if (styleOutput != null || summaryOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  for (final width in [402, 390, 320]) {
    testWidgets('record summary reviews the actual destination at ${width}px', (
      tester,
    ) async {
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
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final deepSeek = AiServiceCredentials(
        AiServiceProfile(
          id: 'deepseek',
          name: 'DeepSeek',
          apiKind: AiApiKind.openAiCompatible,
          baseUrl: 'https://api.deepseek.com',
          models: [
            AiModelProfile(id: 'work', name: '工作', modelId: 'demo-text-model'),
          ],
        ),
        'test-key',
      );
      final lan = AiServiceCredentials(
        AiServiceProfile(
          id: 'lan',
          presetId: 'ollama',
          name: '工作室 Ollama',
          apiKind: AiApiKind.openAiCompatible,
          baseUrl: 'http://192.168.1.20:11434/v1',
          models: [
            AiModelProfile(id: 'qwen', name: '访谈助手', modelId: 'qwen-demo'),
          ],
        ),
        '',
      );
      AiCredentialCatalog catalog(AiServiceCredentials selected) =>
          AiCredentialCatalog(
            services: [deepSeek, lan],
            defaultSummaryServiceId: selected.service.id,
            defaultSummaryModelId: selected.service.models.single.id,
          ).withRemoteProcessingConsent(granted: true);
      final credentials = ShellCredentials(catalog(deepSeek));
      final store = ShellAiDocument();
      final provider = InterviewAiProvider(['访谈总结'].iterator);
      final services = AiServices(
        credentials: credentials,
        provider: provider,
        documentStore: (_) => store,
      );
      final session = sessionSummary(
        id: 'session_2',
        title: '周五产品访谈',
        startedAt: DateTime(2026, 11, 27),
        durationMs: 136000,
        status: SessionStatus.completedWithGaps,
      );
      final experience = FakeSessionExperienceGateway(
        playbackDurationMs: 136000,
        timeline: interviewTimeline(),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: acceptanceRenderBoundary,
          child: productTestApp(
            FakeSessionRepository(initialItems: [session]),
            FakeCaptureGateway(),
            experience: experience,
            aiServices: services,
            theme: summaryOutput == null
                ? null
                : acceptanceTheme(buildProductTheme()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String key) async {
        final button = find.byKey(ValueKey(key));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      await tap('product-session-session_2');
      await tap('product-session-actions');
      expect(find.text('管理记录'), findsNothing);
      expect(
        find.byKey(const Key('export-product-session-action')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('delete-product-session')).hitTestable(),
        findsOneWidget,
      );
      expect(find.text(l10n.rename), findsOneWidget);
      expect(find.text(l10n.deleteRecording), findsOneWidget);
      expect(find.text(l10n.shareAndExport), findsOneWidget);
      if (summaryOutput != null) {
        await saveAcceptanceFrame(tester, summaryOutput, width, 'menu');
      }
      await tap('product-session-export');
      expect(find.byKey(const Key('share-session-text')), findsOneWidget);
      expect(find.byKey(const Key('generate-product-export')), findsOneWidget);
      if (summaryOutput != null) {
        await saveAcceptanceFrame(tester, summaryOutput, width, 'share');
      }
      await tester.ensureVisible(
        find.byKey(const Key('generate-product-export')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('generate-product-export')).hitTestable(),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap('detail-ai-summary-tab');
      expect(find.textContaining('DeepSeek · 工作'), findsOneWidget);
      expect(find.textContaining('《周五产品访谈》'), findsOneWidget);
      expect(
        find.textContaining('https://api.deepseek.com/chat/completions'),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const Key('ai-summary-model-picker')),
      );
      await tester.pumpAndSettle();
      if (summaryOutput != null) {
        await saveAcceptanceFrame(tester, summaryOutput, width, 'scope');
      }
      expect(
        find.descendant(
          of: find.byKey(const Key('ai-generate')),
          matching: find.text('AI 总结'),
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(const Key('ai-generate')));
      await tester.pumpAndSettle();
      if (summaryOutput != null) {
        await saveAcceptanceFrame(tester, summaryOutput, width, 'send');
      }
      credentials.catalog = catalog(lan);
      await tap('ai-generate');
      expect(store.last, isNull);
      expect(find.text(l10n.summaryReviewChanged), findsOneWidget);
      expect(
        find.textContaining('192.168.1.20:11434/v1/chat/completions'),
        findsOneWidget,
      );
      await tap('ai-generate');
      final run = store.last!.runs.single;
      expect(run.endpoint, lan.service.endpoint.toString());
      expect(run.text, '访谈总结');
      expect(provider.lastPayload, contains('先确认配置流程'));
      expect(provider.lastPayload, isNot(contains('优先验证首次配置体验')));
      expect(run.status, AiRunStatus.complete);
      await tester.pumpWidget(const SizedBox());
    });
  }

  group('incomplete recording transcript', () {
    late FakeSessionRepository repository;
    late FakeSessionExperienceGateway experience;
    late InterviewAiProvider provider;
    late ShellAiDocument store;

    Future<void> openApp(WidgetTester tester, {required bool automatic}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.reset);
      repository = FakeSessionRepository(activeSessionTranscriptCount: 1);
      experience = FakeSessionExperienceGateway(
        timeline: [captureTranscript(0)],
      );
      provider = InterviewAiProvider(['访谈总结'].iterator);
      store = ShellAiDocument();
      await tester.pumpWidget(
        productTestApp(
          repository,
          FakeCaptureGateway(),
          postRecordingAiPreference: _MemoryPostAi()..automatic = automatic,
          experience: experience,
          aiServices: AiServices(
            credentials: ShellCredentials(_postRecordingCatalog('first')),
            provider: provider,
            documentStore: (_) => store,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> saveRecording(WidgetTester tester) async {
      await startProductCapture(tester);
      await tester.tap(find.byKey(const Key('end-product-recording')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    }

    for (final automatic in [false, true]) {
      testWidgets(
        'keeps retry and manual summary without prompting or sending (automatic: $automatic)',
        (tester) async {
          await openApp(tester, automatic: automatic);
          experience.phaseOverride = TranscriptionPhase.incomplete;
          await saveRecording(tester);
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
          expect(find.text(l10n.transcriptWriteIncomplete), findsOneWidget);
          expect(find.byKey(const Key('post-ai-generate')), findsNothing);
          expect(provider.lastPayload, isEmpty);
          expect(store.last, isNull);

          await tester.tap(
            find.byKey(const Key('retry-incomplete-transcription')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('confirm-fulltext-refinement')),
            findsOneWidget,
          );
          await tester.tap(find.text(l10n.cancel).last);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('detail-ai-summary-tab')));
          await tester.pumpAndSettle();
          final generate = find.byKey(const Key('ai-generate'));
          await tester.ensureVisible(generate);
          await tester.pumpAndSettle();
          expect(provider.lastPayload, isEmpty);
          await tester.tap(generate);
          await tester.pumpAndSettle();
          expect(provider.lastPayload, contains('第 1 段实时转写内容'));
          expect(store.last!.runs.single.status, AiRunStatus.complete);
        },
      );
    }

    testWidgets(
      'rechecks the transcript when the recording prompt is accepted',
      (tester) async {
        await openApp(tester, automatic: false);
        await saveRecording(tester);
        await tester.pumpAndSettle();
        final confirm = find.byKey(const Key('post-ai-generate'));
        expect(confirm, findsOneWidget);
        experience.phaseOverride = TranscriptionPhase.incomplete;
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(provider.lastPayload, isEmpty);
        expect(store.last, isNull);
      },
    );

    testWidgets(
      'a successful retry enables a summary with the recovered text',
      (tester) async {
        await openApp(tester, automatic: true);
        experience.phaseOverride = TranscriptionPhase.incomplete;
        await saveRecording(tester);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('retry-incomplete-transcription')),
        );
        await tester.pumpAndSettle();
        experience.timelineItems.add(captureTranscript(1));
        await tester.tap(find.byKey(const Key('confirm-fulltext-refinement')));
        await tester.pumpAndSettle();
        expect(experience.manualRefinementCount, 1);
        expect(find.text(l10n.transcriptWriteIncomplete), findsNothing);
        expect(provider.lastPayload, isEmpty);
        await tester.tap(find.byKey(const Key('detail-ai-summary-tab')));
        await tester.pumpAndSettle();
        final generate = find.byKey(const Key('ai-generate'));
        await tester.ensureVisible(generate);
        await tester.pumpAndSettle();
        await tester.tap(generate);
        await tester.pumpAndSettle();
        expect(provider.lastPayload, contains('第 2 段实时转写内容'));
        expect(store.last!.runs.single.status, AiRunStatus.complete);
      },
    );

    testWidgets('write failure stops a waiting summary after leaving detail', (
      tester,
    ) async {
      await openApp(tester, automatic: true);
      experience.phaseOverride = TranscriptionPhase.transcribing;
      await saveRecording(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.text(l10n.transcriptProcessingTranscribing), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('product-session-detail')), findsNothing);

      experience.phaseOverride = TranscriptionPhase.incomplete;
      await tester.pump(const Duration(seconds: 3));
      expect(provider.lastPayload, isEmpty);
      // A later return to idle must not revive the failed recording's job.
      experience.phaseOverride = TranscriptionPhase.idle;
      await tester.pump(const Duration(seconds: 3));
      expect(provider.lastPayload, isEmpty);
      expect(store.last, isNull);

      // The capture fake reuses session_active for each recording.
      repository.items.add(
        sessionSummary(
          id: 'session_active',
          title: '后续访谈',
          startedAt: DateTime(2026, 8, 18, 16),
          durationMs: 4000,
        ),
      );
      experience.timelineItems.add(captureTranscript(1));
      await saveRecording(tester);
      await tester.pumpAndSettle();
      expect(provider.lastPayload, contains('第 2 段实时转写内容'));
      expect(store.last!.runs.single.status, AiRunStatus.complete);
    });
  });

  for (final path in ['menu', 'back', 'disabled', 'replaced']) {
    testWidgets(
      'automatic summary checks preference after leaving detail via $path',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(402, 874);
        addTearDown(tester.view.reset);
        final recordedAt = DateTime.now();
        final title = defaultSessionTitle(recordedAt);
        final repo = FakeSessionRepository(
          initialItems: [
            sessionSummary(
              id: 'session_active',
              title: title,
              startedAt: recordedAt,
              durationMs: 2000,
            ),
          ],
        );
        const reply =
            '## 录音标题\n春季包装评审\n## 一句话结论\n保留米白底色。\n## 简短概览\n讨论了茶叶包装。\n## 关键要点\n- 印刷样张\n## 主要结论\n- 保留底色';
        final delayedPreference = _SlowPost()..automatic = true;
        final provider = InterviewAiProvider([reply].iterator);
        final store = ShellAiDocument();
        await tester.pumpWidget(
          productTestApp(
            repo,
            FakeCaptureGateway(),
            postRecordingAiPreference: delayedPreference,
            experience: FakeSessionExperienceGateway(
              timeline: interviewTimeline(),
            ),
            aiServices: AiServices(
              credentials: ShellCredentials(_postRecordingCatalog('first')),
              provider: provider,
              documentStore: (_) => store,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await startProductCapture(tester);
        await tester.tap(find.byKey(const Key('end-product-recording')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm-end-product-recording')),
        );
        await tester.pumpAndSettle();

        if (path == 'menu') {
          await tester.tap(find.byKey(const Key('product-session-actions')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('detail-search-toggle')), findsOneWidget);
        } else {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('product-session-actions')),
            findsNothing,
          );
        }
        if (path == 'disabled') await delayedPreference.setAutomatic(false);
        if (path == 'replaced') {
          repo.items[0] = sessionSummary(
            id: 'session_active',
            title: '另一次访谈',
            startedAt: recordedAt.add(const Duration(days: 1)),
            durationMs: 2000,
          );
        }
        delayedPreference.gate.complete();
        await tester.pumpAndSettle();
        if (path == 'menu') {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        final shouldGenerate = path == 'menu' || path == 'back';
        expect(provider.lastPayload.isNotEmpty, shouldGenerate);
        expect(store.last?.runs.length ?? 0, shouldGenerate ? 1 : 0);
        expect(find.byKey(const Key('post-ai-generate')), findsNothing);
      },
    );
  }

  testWidgets(
    'newly saved recording asks once, uses current summary default and shows its overview on home',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      const insets = FakeViewPadding(top: 62, bottom: 34);
      tester.view.padding = insets;
      tester.view.viewPadding = insets;
      addTearDown(tester.view.reset);
      final prefs = _MemoryPostAi();
      final store = ShellAiDocument();
      const reply =
          '## 录音标题\n春季包装评审\n## 一句话结论\n保留米白底色。\n## 简短概览\n讨论了茶叶包装。\n## 关键要点\n- 印刷样张\n## 主要结论\n- 保留底色';
      final provider = InterviewAiProvider([reply, reply].iterator);
      final credentials = ShellCredentials(_postRecordingCatalog('first'));
      final recordedAt = DateTime.now();
      Future<void> record(String title, {bool defer = false}) async {
        final repo = FakeSessionRepository(
          initialItems: [
            sessionSummary(
              id: 'session_active',
              title: title,
              startedAt: recordedAt,
              durationMs: 2000,
            ),
          ],
        );
        final app = productTestApp(
          repo,
          FakeCaptureGateway(),
          postRecordingAiPreference: prefs,
          theme: styleOutput == null
              ? null
              : acceptanceTheme(
                  buildProductTheme().copyWith(platform: TargetPlatform.iOS),
                ),
          experience: FakeSessionExperienceGateway(
            timeline: interviewTimeline(),
          ),
          aiServices: AiServices(
            credentials: credentials,
            provider: provider,
            documentStore: (_) => store,
          ),
        );
        await tester.pumpWidget(
          RepaintBoundary(key: acceptanceRenderBoundary, child: app),
        );
        await tester.pumpAndSettle();
        await startProductCapture(tester);
        await tester.tap(find.byKey(const Key('end-product-recording')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm-end-product-recording')),
        );
        await tester.pumpAndSettle();
        if (!prefs.automatic) {
          expect(provider.lastPayload, isEmpty);
          if (defer) {
            if (styleOutput != null) {
              await saveAcceptanceFrame(
                tester,
                styleOutput,
                402,
                'post-save-prompt',
              );
            }
            await tester.tap(find.byKey(const Key('post-ai-always')));
            await tester.pumpAndSettle();
            await tester.tap(find.text(l10n.postAiLater));
            await tester.pumpAndSettle();
            expect(prefs.automatic, isFalse);
            expect(store.last, isNull);
            expect(provider.lastPayload, isEmpty);
            await tester.pumpWidget(const SizedBox());
            await tester.pumpAndSettle();
            return;
          }
          await tester.tap(find.byKey(const Key('post-ai-always')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('post-ai-generate')));
          await tester.pumpAndSettle();
        }
        expect(find.byKey(const Key('post-ai-generate')), findsNothing);
        expect(store.last!.runs.single.status, AiRunStatus.complete);
        expect(
          store.last!.runs.single.serviceId,
          credentials.catalog!.defaultSummaryServiceId,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.text('讨论了茶叶包装。'),
          findsOneWidget,
          reason: '返回首页后应显示 $title 的简介',
        );
        expect(find.text(title == '自定标题' ? title : '春季包装评审'), findsOneWidget);
        final date = find.byKey(const Key('home-group-session_active'));
        final overview = find.text('讨论了茶叶包装。');
        expect(
          tester.getRect(date).bottom,
          lessThanOrEqualTo(tester.getRect(overview).top),
        );
        if (styleOutput != null && title != '自定标题') {
          await saveAcceptanceFrame(
            tester,
            styleOutput,
            402,
            'home-with-overview',
          );
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      }

      await record('这次稍后整理', defer: true);
      await record(defaultSessionTitle(recordedAt));
      expect(prefs.automatic, isTrue);
      store.last = null;
      credentials.catalog = _postRecordingCatalog('second');
      await record('自定标题');
    },
  );

  for (final reopen in [false, true]) {
    testWidgets(
      'approved post-recording AI survives leaving detail (reopen: $reopen)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(402, 874);
        addTearDown(tester.view.reset);
        final recordedAt = DateTime.now();
        final title = defaultSessionTitle(recordedAt);
        final repo = FakeSessionRepository(
          initialItems: [
            sessionSummary(
              id: 'session_active',
              title: title,
              startedAt: recordedAt,
              durationMs: 2000,
            ),
          ],
        );
        const reply =
            '## 录音标题\n春季包装评审\n## 一句话结论\n保留米白底色。\n## 简短概览\n讨论了茶叶包装。\n## 关键要点\n- 印刷样张\n## 主要结论\n- 保留底色';
        final gate = Completer<void>();
        final provider = InterviewAiProvider([reply].iterator, gate: gate);
        final store = ShellAiDocument();
        await tester.pumpWidget(
          productTestApp(
            repo,
            FakeCaptureGateway(),
            postRecordingAiPreference: _MemoryPostAi(),
            experience: FakeSessionExperienceGateway(
              timeline: interviewTimeline(),
            ),
            aiServices: AiServices(
              credentials: ShellCredentials(_postRecordingCatalog('first')),
              provider: provider,
              documentStore: (_) => store,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await startProductCapture(tester);
        await tester.tap(find.byKey(const Key('end-product-recording')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm-end-product-recording')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('post-ai-generate')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(provider.lastPayload, isNotEmpty);
        expect(store.last!.runs.single.status, AiRunStatus.running);
        final runId = store.last!.runs.single.id;
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('product-session-detail')), findsNothing);
        if (reopen) {
          await repo.renameSession('session_active', '我的访谈笔记');
          await tester.tap(
            find.byKey(const ValueKey('home-row-session_active')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump();
          expect(
            find.byKey(const Key('session-ai-summary-pane')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('ai-stop')), findsOneWidget);
          expect(find.byKey(const Key('post-ai-generate')), findsNothing);
        }
        gate.complete();
        await tester.pumpAndSettle();
        expect(store.last!.runs.single.id, runId);
        expect(store.last!.runs.single.status, AiRunStatus.complete);
        if (reopen) {
          expect(find.byKey(const Key('ai-stop')), findsNothing);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(find.text(reopen ? '我的访谈笔记' : '春季包装评审'), findsOneWidget);
        expect(find.text('讨论了茶叶包装。'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'remembering future recording consent still checks the target shown today',
    (tester) async {
      final prefs = _MemoryPostAi();
      final credentials = ShellCredentials(_postRecordingCatalog('first'));
      final provider = InterviewAiProvider(const <String>[].iterator);
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          postRecordingAiPreference: prefs,
          experience: FakeSessionExperienceGateway(
            timeline: interviewTimeline(),
          ),
          aiServices: AiServices(
            credentials: credentials,
            provider: provider,
            documentStore: (_) => ShellAiDocument(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await startProductCapture(tester);
      await tester.tap(find.byKey(const Key('end-product-recording')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('post-ai-always')));
      await tester.pumpAndSettle();
      credentials.catalog = _postRecordingCatalog('changed');
      await tester.tap(find.byKey(const Key('post-ai-generate')));
      await tester.pumpAndSettle();
      expect(prefs.automatic, isFalse);
      expect(provider.lastPayload, isEmpty);
      expect(find.text(l10n.summaryReviewChanged), findsOneWidget);
    },
  );
}

AiCredentialCatalog _postRecordingCatalog(String id) => AiCredentialCatalog(
  services: [
    AiServiceCredentials(
      AiServiceProfile(
        id: id,
        name: id == 'first' ? '访谈助手' : '备用服务',
        apiKind: AiApiKind.openAiCompatible,
        baseUrl: 'https://example.com/v1',
        models: [
          AiModelProfile(id: 'model', name: '摘要模型', modelId: 'test-model'),
        ],
      ),
      'key',
    ),
  ],
  defaultSummaryServiceId: id,
  defaultSummaryModelId: 'model',
);

class _SlowPost extends _MemoryPostAi {
  final gate = Completer<void>();
  @override
  Future<void> initialize() => gate.future;
}

class _MemoryPostAi extends PostRecordingAiPreference {
  @override
  bool automatic = false;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> setAutomatic(bool value) async {
    automatic = value;
    notifyListeners();
  }
}

class _RetryDocument extends ShellAiDocument {
  _RetryDocument(this.failOnce, {this.onStatus = AiRunStatus.complete});
  final AiRunStatus onStatus;
  bool failOnce;

  @override
  Future<void> save(AiDocument value) async {
    if (failOnce && value.runs.lastOrNull?.status == onStatus) {
      failOnce = false;
      throw StateError('simulated write failure');
    }
    await super.save(value);
  }
}

class _SummaryReplies implements AiProvider {
  _SummaryReplies(this.replies);
  final List<String> replies;
  String lastInput = '';
  int calls = 0;
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) async* {
    lastInput = messages.map((m) => m.content).join('\n');
    final reply = replies[calls++];
    yield AiStreamEvent(text: reply.substring(0, 19));
    yield AiStreamEvent(text: reply.substring(19));
    yield const AiStreamEvent(totalTokens: 2609, finished: true);
  }
}
