import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/l10n/language_controller.dart';
import 'package:momentai/product/product_shell.dart';
import 'package:momentai/product/product_theme.dart';

import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';
import 'support/product/transfer.dart';

void main() {
  for (final language in ['en', 'zh']) {
    for (final size in [
      const Size(466, 678),
      const Size(678, 466),
      const Size(669, 951),
      const Size(951, 669),
      const Size(402, 874),
      const Size(874, 402),
      const Size(1032, 1376),
      const Size(1376, 1032),
      const Size(508, 1376),
      const Size(320, 1024),
    ]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'home keeps long records clear of its action at $size / $scale ($language)',
          (tester) async {
            setApplicationLanguage(language);
            addTearDown(() => setApplicationLanguage('zh'));
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final capture = FakeCaptureGateway();
            final repository = FakeSessionRepository(
              initialItems: List.generate(
                6,
                (index) => sessionSummary(
                  id: 'long_$index',
                  title: language == 'en'
                      ? 'Product design conversation about recording, learning and lasting memories $index'
                      : '关于记录、学习与长久记忆的产品设计讨论和周末灵感随想 $index',
                  startedAt: DateTime(2026, 11, 14 - index, 9),
                  durationMs: 444000 + index * 1000,
                  imageCount: 1,
                  bookmarkCount: 1,
                ),
              ),
            );
            await tester.pumpWidget(productTestApp(repository, capture));
            await tester.pumpAndSettle();
            final action = find.byKey(const Key('product-primary-action'));
            final list = find.byKey(const PageStorageKey('product-home'));
            final viewport = tester.getRect(list);
            expect(viewport.contains(tester.getCenter(action)), isTrue);
            expect(action.hitTestable(), findsOneWidget);
            // Reach the third card's metadata, including in short landscape windows.
            final duration = find.textContaining('07:26');
            await tester.scrollUntilVisible(
              duration,
              160,
              scrollable: find
                  .descendant(of: list, matching: find.byType(Scrollable))
                  .first,
            );
            await tester.pumpAndSettle();
            final metadata = tester.getRect(duration);
            expect(metadata.top, greaterThanOrEqualTo(viewport.top));
            expect(metadata.bottom, lessThanOrEqualTo(viewport.bottom));
            expect(metadata.overlaps(tester.getRect(action)), isFalse);
            await tester.tap(duration);
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('product-session-detail')),
              findsOneWidget,
            );
            await tester.tap(find.byType(BackButton));
            await tester.pumpAndSettle();
            await tester.tap(action);
            await tester.pumpAndSettle();
            expect(capture.startTitles, hasLength(1));
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets(
    'switching language keeps an active capture and navigation alive',
    (tester) async {
      final languages = LanguageController(
        store: MemoryLanguagePreferences(),
        systemLocale: () => const Locale('zh'),
        nativeSync: (_) async {},
      );
      await languages.initialize();
      addTearDown(languages.dispose);
      addTearDown(() => setApplicationLanguage('zh'));
      final capture = FakeCaptureGateway();
      final home = MomentAIProductShell(
        captureGateway: capture,
        sessionRepository: FakeSessionRepository(),
        sessionExperienceGateway: FakeSessionExperienceGateway(),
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
      await startProductCapture(tester);
      final original = tester.state(
        find.byType(MomentAIProductShell, skipOffstage: false),
      );
      final sessionId = capture.current.sessionId;
      await languages.select(AppLanguage.en);
      await tester.pumpAndSettle();
      expect(capture.current.sessionId, sessionId);
      expect(capture.startTitles, hasLength(1));
      expect(capture.stopCount, 0);
      expect(capture.recordingPauseCount, 0);
      expect(
        tester.state(find.byType(MomentAIProductShell, skipOffstage: false)),
        same(original),
      );
      expect(find.text('Recording'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  test('SessionSummary parses native product fields', () {
    final summary = SessionSummary.fromMap({
      'sessionId': 'session_1',
      'directory': '/tmp/session_1',
      'title': '用户访谈',
      'state': 'completed_with_gaps',
      'startedAtWall': '2026-08-17T12:00:00Z',
      'stoppedAtWall': '2026-08-17T12:10:00Z',
      'durationSamples': 160000,
      'durationMs': 10000,
      'chunkCount': 10,
      'transcriptCount': 4,
      'imageCount': 2,
      'thoughtCount': 1,
      'bookmarkCount': 3,
      'recoveryCount': 1,
      'hasConfirmedGaps': true,
      'exportAvailable': true,
    });

    expect(summary.status, SessionStatus.completedWithGaps);
    expect(summary.anchorCount, 6);
    expect(summary.hasConfirmedGaps, isTrue);
    expect(summary.exportAvailable, isTrue);
    expect(summary.showAudioGapWarning, isTrue);
  });

  testWidgets('return to 25th recording after search', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final xp = _CountReads();
    final repository = FakeSessionRepository(
      initialItems: List.generate(
        40,
        (i) => sessionSummary(
          id: 's$i',
          title: '访谈 $i',
          startedAt: DateTime(2026, 12, 14).subtract(Duration(hours: i)),
          durationMs: 65000,
        ),
      ),
    );
    await tester.pumpWidget(
      productTestApp(
        repository,
        FakeCaptureGateway(),
        experience: xp,
        theme: buildProductTheme().copyWith(platform: TargetPlatform.iOS),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('records-search-field'));
    await tester.enterText(field, '访谈');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final view = find.byKey(const PageStorageKey('product-home'));
    final scroll = find
        .descendant(of: view, matching: find.byType(Scrollable))
        .first;
    final row = find.byKey(const ValueKey('home-row-s24'));
    await tester.scrollUntilVisible(row, 350, scrollable: scroll);
    await tester.pumpAndSettle();
    double offset() => tester.state<ScrollableState>(scroll).position.pixels;
    final start = offset();
    expect(start, greaterThan(1000));
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-session-actions')), findsOneWidget);
    final reads = xp.reads;
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(
      offset(),
      closeTo(start, 1),
      reason: 'keep position when backing out of details',
    );
    expect(xp.reads, reads);
    expect(row.hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('tab-ai')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.home_outlined));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(offset(), closeTo(start, 1));
    expect(xp.reads, reads);
    expect(row.hitTestable(), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    final beforeRemoval = xp.reads;
    repository.items.removeWhere((r) => r.sessionId == 's2');
    repository.items[3] = copySummary(repository.items[3], title: 'changed');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(row.hitTestable(), findsOneWidget);
    expect(xp.reads, beforeRemoval);
    await tester.tap(row);
    await tester.pumpAndSettle();
    repository.items.removeWhere((r) => r.sessionId == 's24');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    expect(find.byKey(const ValueKey('home-row-s25')), findsOneWidget);
  });

  testWidgets(
    'local search opens late timeline hits and plays their exact samples',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final timeline = List.generate(
        65,
        (index) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'search_segment_$index',
          'sampleOffset': index * 16000 + 53,
          'endSample': (index + 1) * 16000 + 53,
          'text': index == 61
              ? '目标 目标'
              : index == 62
              ? '目标'
              : '普通第 $index 段',
        }),
      );
      final experience = FakeSessionExperienceGateway(timeline: timeline);
      final repository = FakeSessionRepository(
        initialItems: [
          sessionSummary(
            id: 'session_2',
            title: '搜索访谈',
            startedAt: DateTime(2026, 8, 30),
            durationMs: 65000,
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
      await tester.tap(find.text('首页').last);
      await tester.pumpAndSettle();
      final field = find.byKey(const Key('records-search-field'));
      const titleQuery = '访谈';
      await tester.enterText(field, titleQuery);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('search-session-session_2')),
        findsOneWidget,
      );
      const transcriptQuery = '目标';
      await tester.enterText(field, transcriptQuery);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final firstHit = find.byKey(
        const ValueKey('search-hit-session_2-search_segment_61:0'),
      );
      await tester.ensureVisible(firstHit);
      await tester.tap(firstHit);
      await tester.pumpAndSettle();
      expect(find.text('1/3'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('product-timeline-search_segment_61')),
        findsOneWidget,
      );
      expect(experience.lastPlaybackSample, -1);
      await tester.tap(find.byKey(const Key('detail-search-next')));
      await tester.pumpAndSettle();
      expect(find.text('2/3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-search-next')));
      await tester.pumpAndSettle();
      expect(find.text('3/3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-search-play')));
      await tester.pumpAndSettle();
      expect(experience.lastPlaybackSample, 62 * 16000 + 53);
      expect(experience.lastAnchorId, 'search_segment_62');
      await tester.tap(find.byKey(const Key('detail-search-previous')));
      await tester.pumpAndSettle();
      experience.emitPlaybackPosition(64 * 16000 + 53);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail-return-to-playback')),
        findsOneWidget,
      );
      expect(find.text('2/3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-return-to-playback')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('product-timeline-search_segment_64')),
        findsOneWidget,
      );
      await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      expect(find.byKey(const Key('detail-search-field')), findsNothing);
    },
  );

  testWidgets('stale list search hits are revalidated before navigation', (
    tester,
  ) async {
    final timeline = [
      TimelineItem.fromMap({
        'kind': 'transcript',
        'segmentId': 'stale',
        'sampleOffset': 16053,
        'endSample': 32000,
        'text': '旧关键词',
      }),
    ];
    final experience = FakeSessionExperienceGateway(timeline: timeline);
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('records-search-field')),
      '旧关键词',
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    timeline[0] = TimelineItem.fromMap({
      'kind': 'transcript',
      'segmentId': 'stale',
      'sampleOffset': 16053,
      'endSample': 32000,
      'text': '更新后的文字',
    });
    await tester.tap(
      find.byKey(const ValueKey('search-hit-session_2-stale:0')),
    );
    await tester.pumpAndSettle();
    expect(find.text('未找到匹配项'), findsOneWidget);
    expect(find.text('文字已更新或无法读取，请重新选择搜索结果。'), findsOneWidget);
    expect(experience.lastPlaybackSample, -1);
    expect(
      tester
          .widget<TextButton>(find.byKey(const Key('detail-search-play')))
          .onPressed,
      isNull,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配内容，请尝试其他关键词。'), findsOneWidget);
  });

  testWidgets(
    'home shares only confirmed text and opens AI with the same selection',
    (tester) async {
      final transfer = FakeTransferGateway();
      final repository = FakeSessionRepository();
      await tester.pumpWidget(
        productTestApp(repository, FakeCaptureGateway(), transfer: transfer),
      );
      await tester.pumpAndSettle();
      await tester.longPress(
        find.byKey(const ValueKey('product-session-session_2')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.homeSelectRecords));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.homeShare));
      await tester.pumpAndSettle();
      expect(transfer.sharedPlainText, isEmpty);
      await tester.tap(find.byKey(const Key('home-confirm-share')));
      await tester.pumpAndSettle();
      expect(transfer.sharedPlainText.single, startsWith('现场访谈'));
      expect(transfer.sharedSessionIds, ['session_2']);
      expect(transfer.sharedPlainText.single, isNot(contains('课程笔记')));
      await tester.tap(find.text(l10n.homeAskAi));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai-hub-input')), findsOneWidget);
      expect(find.byKey(const Key('ai-attached-session_2')), findsOneWidget);
      expect(find.text('现场访谈'), findsOneWidget);
      await tester.tap(find.byKey(const Key('ai-hub-new')));
      await tester.pumpAndSettle();
      expect(find.byTooltip(l10n.aiHubAttach), findsOneWidget);
      expect(find.text('现场访谈'), findsNothing);
    },
  );

  testWidgets('renders product home and real session list', (tester) async {
    final repository = FakeSessionRepository();
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(productTestApp(repository, capture));
    await tester.pumpAndSettle();

    expect(find.text('MomentAI'), findsOneWidget);
    expect(find.byKey(const Key('home-record')).hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const Key('product-primary-action')),
          )
          .tooltip,
      l10n.startRecording,
    );
    expect(find.text('现场访谈'), findsWidgets);

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    final records = find.byKey(const PageStorageKey('product-home'));
    expect(
      find.descendant(of: records, matching: find.text('现场访谈')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: records, matching: find.text('课程笔记')),
      findsOneWidget,
    );
    expect(repository.listCount, greaterThanOrEqualTo(1));
  });

  testWidgets('starts and safely ends from the product flow', (tester) async {
    final repository = FakeSessionRepository();
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(productTestApp(repository, capture));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('product-primary-action')));
    await tester.pumpAndSettle();

    expect(find.text('开始一条记录'), findsNothing);
    expect(capture.startTitles, hasLength(1));
    expect(capture.startTitles.single, endsWith(' 的记录'));
    expect(find.byKey(const Key('product-capture-duration')), findsOneWidget);
    expect(find.text('已安全保存到'), findsNothing);

    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pumpAndSettle();

    expect(capture.stopCount, 1);
    expect(find.byKey(const Key('product-capture-complete')), findsNothing);
    expect(find.byKey(const Key('finish-product-capture')), findsNothing);
    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(find.text('产品化录音'), findsWidgets);
    expect(find.byKey(const Key('capture-saved-confirmation')), findsOneWidget);
    expect(repository.getSessionCount, 1);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-primary-action')), findsOneWidget);
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const Key('product-primary-action')),
          )
          .tooltip,
      l10n.startRecording,
    );
  });

  testWidgets('terminal updates navigate only once while details are loading', (
    tester,
  ) async {
    final gate = Completer<void>();
    final repository = FakeSessionRepository(getSessionGate: gate);
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(productTestApp(repository, capture));
    await tester.pumpAndSettle();

    await startProductCapture(tester);
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(repository.getSessionCount, 1);
    expect(find.text('录音已保存，正在打开详情…'), findsOneWidget);

    capture.emit(capture.current);
    capture.emit(capture.current);
    await tester.pump();
    expect(repository.getSessionCount, 1);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(repository.getSessionCount, 1);
  });

  testWidgets('a transient detail read failure stays recoverable', (
    tester,
  ) async {
    final repository = FakeSessionRepository(getSessionFailuresRemaining: 1);
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(productTestApp(repository, capture));
    await tester.pumpAndSettle();

    await startProductCapture(tester);
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('录音已保存。请从首页重新打开。'), findsOneWidget);
    expect(find.byKey(const Key('retry-open-capture-details')), findsOneWidget);
    expect(repository.getSessionCount, 1);

    await tester.tap(find.byKey(const Key('retry-open-capture-details')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(repository.getSessionCount, 2);
  });

  testWidgets('leaves capture for home without stopping active recording', (
    tester,
  ) async {
    final capture = FakeCaptureGateway();
    await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await startProductCapture(tester);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('返回首页并继续录音？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm-background-recording')));
    await tester.pumpAndSettle();

    expect(capture.stopCount, 0);
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const Key('product-primary-action')),
          )
          .tooltip,
      l10n.keepRecording,
    );
    expect(find.text('正在录音'), findsWidgets);

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('product-model-version')).hitTestable(),
      220,
    );
    await tester.tap(find.byKey(const Key('product-model-version')));
    await tester.pumpAndSettle();
    expect(find.textContaining('录音正在进行'), findsOneWidget);
  });

  testWidgets('keeps the product shell usable at 390pt width', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      productTestApp(FakeSessionRepository(), FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-primary-action')), findsOneWidget);

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('settings-storage')),
      180,
      scrollable: find
          .descendant(
            of: find.byKey(const PageStorageKey('product-settings')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('settings-storage')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('meets labeled target, iOS target, and contrast guidelines', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      productTestApp(FakeSessionRepository(), FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();

    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));

    await tester.tap(find.byKey(const Key('tab-ai')));
    await tester.pumpAndSettle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    await startProductCapture(tester);
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    semantics.dispose();
  });

  testWidgets('keeps core tasks usable with 2x Dynamic Type at 390pt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final capture = FakeCaptureGateway();
    capture.timelineItems.addAll([
      captureTranscript(0),
      TimelineItem.fromMap({
        'kind': 'captureEvent',
        'eventId': 'capture_image_accessibility',
        'type': 'image',
        'captureState': 'committed',
        'sampleOffset': 48000,
        'atMs': 3000,
        'assetPath': '/tmp/missing-capture-accessibility-image.jpg',
        'wallTime': '2026-08-30T12:00:03Z',
      }),
    ]);

    await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-primary-action')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const PageStorageKey('product-home')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('play-image-evt_image_product')),
      220,
      scrollable: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('settings-storage')),
      180,
      scrollable: find
          .descendant(
            of: find.byKey(const PageStorageKey('product-settings')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('settings-storage')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('product-primary-action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-capture-page')), findsOneWidget);
    await tester.drag(
      find.byKey(const Key('product-capture-page')),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(
        const ValueKey('product-timeline-capture_image_accessibility'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('end-product-recording')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('omits diagnostics when no internal route is injected', (
    tester,
  ) async {
    await tester.pumpWidget(
      productTestApp(FakeSessionRepository(), FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('open-diagnostics')), findsNothing);
    expect(find.text('开发者控制台'), findsNothing);
  });

  testWidgets('opens diagnostics only when an internal route is injected', (
    tester,
  ) async {
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        diagnosticsBuilder: (_) =>
            const Scaffold(body: Center(child: Text('内部诊断占位页'))),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('open-diagnostics')),
      220,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-diagnostics')));
    await tester.pumpAndSettle();

    expect(find.text('内部诊断占位页'), findsOneWidget);
  });

  testWidgets('renames, exports before deletion, and then deletes atomically', (
    tester,
  ) async {
    final repository = FakeSessionRepository();
    final experience = FakeSessionExperienceGateway();
    await tester.pumpWidget(
      productTestApp(repository, FakeCaptureGateway(), experience: experience),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();

    await tapDetailMenuAction(tester, const Key('rename-product-session'));
    await tester.enterText(
      find.byKey(const Key('rename-product-session-input')),
      '新版现场访谈',
    );
    await tester.tap(find.byKey(const Key('save-product-session-name')));
    await tester.pumpAndSettle();
    expect(repository.renameCount, 1);
    expect(find.text('新版现场访谈'), findsWidgets);

    await tapDetailMenuAction(tester, const Key('delete-product-session'));
    expect(find.text('彻底删除这条记录？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('export-before-product-delete')));
    await tester.pumpAndSettle();
    expect(experience.exportCount, 1);
    expect(repository.deleteCount, 0);
    expect(find.text('分享与导出'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tapDetailMenuAction(tester, const Key('delete-product-session'));
    await tester.tap(find.byKey(const Key('confirm-product-delete')));
    await tester.pumpAndSettle();
    expect(repository.deleteCount, 1);
    expect(find.byKey(const Key('product-session-detail')), findsNothing);
    expect(find.text('新版现场访谈'), findsNothing);
  });

  testWidgets('preserves rename input when the native write fails', (
    tester,
  ) async {
    final repository = FakeSessionRepository(failRename: true);
    await tester.pumpWidget(productTestApp(repository, FakeCaptureGateway()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await tapDetailMenuAction(tester, const Key('rename-product-session'));
    await tester.enterText(
      find.byKey(const Key('rename-product-session-input')),
      '不会丢失的名称',
    );
    await tester.tap(find.byKey(const Key('save-product-session-name')));
    await tester.pumpAndSettle();

    expect(find.text('名称未修改，输入内容已保留；请重试。'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const Key('rename-product-session-input')),
          )
          .controller
          ?.text,
      '不会丢失的名称',
    );
  });

  testWidgets('keeps the session when permanent deletion fails', (
    tester,
  ) async {
    final repository = FakeSessionRepository(failDelete: true);
    await tester.pumpWidget(productTestApp(repository, FakeCaptureGateway()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await tapDetailMenuAction(tester, const Key('delete-product-session'));
    await tester.tap(find.byKey(const Key('confirm-product-delete')));
    await tester.pumpAndSettle();

    expect(repository.deleteCount, 1);
    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(find.text('删除未完成，请重试。'), findsOneWidget);
    expect(
      repository.items.any((item) => item.sessionId == 'session_2'),
      isTrue,
    );
  });
}

class _CountReads extends FakeSessionExperienceGateway {
  int reads = 0;
  @override
  Future<List<TimelineItem>> timeline(String directory) async {
    reads++;
    return super.timeline(directory);
  }
}
