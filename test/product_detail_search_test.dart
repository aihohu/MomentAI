import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/local_search.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/widgets/product_timeline_card.dart';
import 'package:momentai/product/widgets/searchable_full_text.dart';
import 'package:momentai/product/widgets/virtual_full_text.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

void main() {
  final archiveSearchOutput =
      Platform.environment['MOMENT_ARCHIVE_SEARCH_ACCEPTANCE_OUTPUT'];
  if (archiveSearchOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  testWidgets(
    'long full text virtualizes and searches beyond the mounted viewport',
    (tester) async {
      final timeline = List.generate(
        900,
        (i) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'long_$i',
          'sampleOffset': i * 16000,
          'endSample': (i + 1) * 16000,
          'text': '${i == 870 ? '远处目标' : '普通内容'}第$i段，${'这是用于检查长全文滚动的句子。' * 5}',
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
      await tester.ensureVisible(find.byKey(const Key('detail-fulltext-tab')));
      await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
      await tester.pumpAndSettle();
      expect(find.byType(VirtualFullText), findsOneWidget);
      expect(find.byType(SearchableFullText), findsNothing);
      await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      await tester.enterText(
        find.byKey(const Key('detail-search-field')),
        '远处目标',
      );
      await tester.pumpAndSettle();
      final reader = tester.widget<VirtualFullText>(
        find.byType(VirtualFullText),
      );
      final state = tester.state<VirtualFullTextState>(
        find.byType(VirtualFullText),
      );
      final range = searchTextRanges(reader.text, '远处目标').single;
      final rect = state.matchRect(range);
      expect(rect, isNotNull);
      final viewport = tester.getRect(
        find.byKey(const Key('product-session-detail')),
      );
      expect(rect!.top, greaterThanOrEqualTo(viewport.top));
      expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
      await tester.tap(find.byKey(const Key('detail-search-play')));
      await tester.pumpAndSettle();
      expect(experience.lastPlaybackSample, 870 * 16000);
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [390, 320]) {
    testWidgets(
      'unanchored archive search opens the selected full-text match at $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 390 ? 844 : 640,
        );
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        const content =
            '优先验证首次配置体验。\n\n先确认配置流程，再讨论页面细节。下一轮我们再请一位第一次用的人，从开始录音走到回听，把需要解释的地方标出来。';
        final experience = FakeSessionExperienceGateway(
          timeline: [],
          refinementSnapshot: FullTextRefinementSnapshot(
            status: FullTextRefinementStatus.ready,
            document: RefinedFullTextDocument.fromMap({
              'sessionId': 'session_2',
              'fullText': content,
            }),
          ),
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
                    startedAt: DateTime(2026, 11, 27),
                    durationMs: 136000,
                  ),
                ],
              ),
              FakeCaptureGateway(),
              experience: experience,
              theme: archiveSearchOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final field = find.byKey(const Key('records-search-field'));
        const query = '配置';
        await tester.enterText(field, query);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        final second = content.lastIndexOf(query);
        final hit = find.byKey(
          ValueKey('search-hit-session_2-fullText:$second'),
        );
        if (hit.hitTestable().evaluate().isEmpty) {
          await Scrollable.ensureVisible(
            tester.element(hit),
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          );
        }
        await tester.pumpAndSettle();
        expect(
          (tester.widget<ListTile>(hit).subtitle! as Text).data,
          l10n.fullText,
        );
        if (archiveSearchOutput != null) {
          await saveAcceptanceFrame(tester, archiveSearchOutput, width, 'home');
        }
        await tester.tap(hit);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('detail-search-field')))
              .decoration!
              .labelText,
          l10n.searchFullText,
        );
        final textView = tester.widget<SearchableFullText>(
          find.byType(SearchableFullText),
        );
        expect(textView.activeRange?.start, second);
        _expectFullTextMatchVisible(tester, query, 1);
        final play = tester.widget(find.byKey(const Key('detail-search-play')));
        expect(
          play is IconButton ? play.onPressed : (play as TextButton).onPressed,
          isNull,
        );
        expect(experience.lastPlaybackSample, -1);
        if (archiveSearchOutput != null) {
          await saveAcceptanceFrame(
            tester,
            archiveSearchOutput,
            width,
            'detail',
          );
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller!.text, query);
        expect(hit, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'detail search uses the selected text layer and remains usable at 2x',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final timeline = [
        TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'layer',
          'sampleOffset': 16053,
          'endSample': 32000,
          'text': '实时原词',
        }),
      ];
      final experience = FakeSessionExperienceGateway(
        timeline: timeline,
        refinementSnapshot: FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.ready,
          document: RefinedFullTextDocument(
            sessionId: 'session_2',
            modelId: senseVoiceFullTextModelId,
            fullText: '精修新词',
            sourceAudioSamples: 32000,
            sampleRate: 16000,
            createdAt: DateTime.utc(2026, 8, 30),
            segments: const [],
            initializationMs: 0,
            decodeMs: 0,
            realTimeFactor: 0,
            peakRssBytes: 0,
            sourceTimelineFingerprint: sourceTimelineFingerprint(
              refinementTimelineSources(timeline),
            ),
            timelineProjection: const [
              RefinedTimelineSegment(
                segmentId: 'layer',
                startSample: 16053,
                endSample: 32000,
                refinedText: '精修新词',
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
      await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      await tester.enterText(
        find.byKey(const Key('detail-search-field')),
        '精修',
      );
      await tester.pumpAndSettle();
      expect(find.text('1/1'), findsOneWidget);
      final menu = find.byKey(const Key('timeline-text-layer-menu'));
      await tester.ensureVisible(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('timeline-text-layer-live')));
      await tester.pumpAndSettle();
      expect(find.text('未找到匹配项'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('detail-search-field')),
        '实时',
      );
      await tester.pumpAndSettle();
      expect(find.text('1/1'), findsOneWidget);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('detail search fills the space above the playback bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      productTestApp(FakeSessionRepository(), FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await tapDetailMenuAction(tester, const Key('detail-search-toggle'));

    final detail = find.byKey(const Key('product-session-detail'));
    final scaffold = tester.widget<Scaffold>(
      find.ancestor(of: detail, matching: find.byType(Scaffold)).first,
    );
    final body = tester.getRect(find.byWidget(scaffold.body!));
    final timeline = tester.getRect(detail);
    expect(
      timeline.bottom,
      closeTo(body.bottom, 1),
      reason:
          'Opening an empty search must not leave unused half-screen space.',
    );
    final searchField = find.byKey(const Key('detail-search-field'));
    expect(tester.widget<TextField>(searchField).focusNode!.hasFocus, isTrue);
    const missingQuery = '不存在的关键词';
    await tester.enterText(searchField, missingQuery);
    await tester.pumpAndSettle();
    expect(tester.getRect(detail).bottom, closeTo(body.bottom, 1));
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(tester.getRect(detail).bottom, closeTo(body.bottom, 1));
    await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
    expect(find.byKey(const Key('detail-search-field')), findsNothing);
    expect(tester.getRect(detail).bottom, closeTo(body.bottom, 1));
  });

  testWidgets(
    'detail search actions stay tappable with large text and keyboard',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 62);
      tester.view.viewPadding = const FakeViewPadding(top: 62, bottom: 34);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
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
      await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      await tester.enterText(
        find.byKey(const Key('detail-search-field')),
        experience.timelineItems.firstWhere((item) => item.isTranscript).text,
      );
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 336);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      final panelRect = tester.getRect(
        find.byKey(const Key('detail-search-panel')),
      );
      for (final key in [
        'detail-search-previous',
        'detail-search-next',
        'detail-search-play',
      ]) {
        expect(
          find.byKey(Key(key)).hitTestable(),
          findsOneWidget,
          reason: '$key must be usable without scrolling a hidden toolbar.',
        );
        final buttonRect = tester.getRect(find.byKey(Key(key)));
        expect(buttonRect.top, greaterThanOrEqualTo(panelRect.top));
        expect(buttonRect.bottom, lessThanOrEqualTo(panelRect.bottom));
      }
      final playGesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('detail-search-play'))),
      );
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('detail-search-field')))
            .focusNode!
            .hasFocus,
        isTrue,
        reason: 'Do not relayout the toolbar before the first tap completes.',
      );
      await playGesture.up();
      await tester.pumpAndSettle();
      expect(
        experience.lastPlaybackSample,
        experience.timelineItems
            .firstWhere((item) => item.isTranscript)
            .sampleOffset,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('detail-search-field')))
            .focusNode!
            .hasFocus,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final (refined, withSpeakers) in [
    (false, true),
    (true, true),
    (true, false),
  ]) {
    testWidgets(
      'merged turns keep late search anchors, glyph visibility and playback selection: refined=$refined speakers=$withSpeakers',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final timeline = _fullTextSearchTimeline();
        final experience = FakeSessionExperienceGateway(timeline: timeline);
        if (withSpeakers) {
          experience.speakerSnapshot = SpeakerDiarizationSnapshot(
            status: SpeakerDiarizationStatus.ready,
            document: experience.speakerDocument(
              sessionId: 'session_2',
              requestedSpeakerCount: 1,
            ),
          );
        }
        if (refined) {
          experience.refinementSnapshot = FullTextRefinementSnapshot(
            status: FullTextRefinementStatus.ready,
            document: RefinedFullTextDocument(
              sessionId: 'session_2',
              modelId: senseVoiceFullTextModelId,
              fullText: timeline.map((i) => i.text).join(),
              sourceAudioSamples: timeline.last.endSample,
              sampleRate: 16000,
              createdAt: DateTime.utc(2026, 9, 22),
              segments: const [],
              initializationMs: 0,
              decodeMs: 0,
              realTimeFactor: 0,
              peakRssBytes: 0,
              sourceTimelineFingerprint: sourceTimelineFingerprint(
                refinementTimelineSources(timeline),
              ),
              timelineProjection: [
                for (final item in timeline)
                  RefinedTimelineSegment(
                    segmentId: item.eventId,
                    startSample: item.sampleOffset,
                    endSample: item.endSample,
                    refinedText: item.text,
                    fallback: false,
                  ),
              ],
            ),
          );
        }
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
        await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
        await tester.enterText(
          find.byKey(const Key('detail-search-field')),
          '目标',
        );
        await tester.pumpAndSettle();
        expect(find.text('1/2'), findsOneWidget);
        await tester.tap(find.byKey(const Key('detail-search-next')));
        await tester.pumpAndSettle();
        final activeRow = find.byWidgetPredicate(
          (w) => w is ProductTimelineRow && w.activeSearchRange != null,
        );
        final row = tester.widget<ProductTimelineRow>(activeRow);
        if (refined) {
          expect(row.item.sampleOffset, greaterThan(0));
          expect(
            row.item.sampleOffset,
            lessThanOrEqualTo(timeline[61].sampleOffset),
          );
          expect(row.displayText, contains('目标第61段'));
          expect(row.displayText!.length, lessThan(300));
          expect(row.speakerLabel == null, !withSpeakers);
        } else {
          expect(row.item.playbackId, timeline.first.playbackId);
          expect(row.displayText, timeline.map((i) => i.text).join(' '));
        }
        final rich = find
            .descendant(of: activeRow, matching: find.byType(RichText))
            .evaluate()
            .map((e) => e.renderObject)
            .whereType<RenderParagraph>()
            .firstWhere((r) => r.text.toPlainText() == row.displayText);
        final boxes = rich.getBoxesForSelection(
          TextSelection(
            baseOffset: row.activeSearchRange!.start,
            extentOffset: row.activeSearchRange!.end,
          ),
        );
        final rect = boxes.first.toRect().shift(
          rich.localToGlobal(Offset.zero),
        );
        final viewport = tester.getRect(
          find.byKey(const Key('product-session-detail')),
        );
        expect(rect.top, greaterThanOrEqualTo(viewport.top));
        expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
        await tester.tap(find.byKey(const Key('detail-search-play')));
        await tester.pumpAndSettle();
        expect(experience.lastPlaybackSample, timeline[61].sampleOffset);
        expect(experience.lastAnchorId, timeline[61].eventId);
        expect(tester.widget<ProductTimelineRow>(activeRow).selected, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final withSpeakers in [false, true]) {
    testWidgets(
      'full text search reveals late glyphs and plays exact anchors: speakers=$withSpeakers',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final timeline = _fullTextSearchTimeline();
        final experience = FakeSessionExperienceGateway(timeline: timeline);
        if (withSpeakers) {
          experience.speakerSnapshot = SpeakerDiarizationSnapshot(
            status: SpeakerDiarizationStatus.ready,
            document: experience.speakerDocument(
              sessionId: 'session_2',
              requestedSpeakerCount: 2,
            ),
          );
        }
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
        await tester.ensureVisible(
          find.byKey(const Key('detail-fulltext-tab')),
        );
        await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
        await tester.pumpAndSettle();
        await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
        final field = find.byKey(const Key('detail-search-field'));
        expect(tester.widget<TextField>(field).decoration!.labelText, '搜索全文');
        const query = '目标';
        await tester.enterText(field, query);
        await tester.pumpAndSettle();
        expect(find.text('1/2'), findsOneWidget);
        _expectFullTextMatchVisible(tester, query, 0);
        expect(experience.lastPlaybackSample, -1);
        await tester.tap(find.byKey(const Key('detail-search-next')));
        await tester.pumpAndSettle();
        expect(find.text('2/2'), findsOneWidget);
        _expectFullTextMatchVisible(tester, query, 1);
        await tester.tap(find.byKey(const Key('detail-search-play')));
        await tester.pumpAndSettle();
        expect(experience.lastPlaybackSample, 61 * 16000 + 53);
        expect(experience.lastAnchorId, 'full_segment_61');
        expect(tester.widget<TextField>(field).decoration!.labelText, '搜索全文');
        await tester.tap(find.byKey(const Key('detail-search-previous')));
        await tester.pumpAndSettle();
        _expectFullTextMatchVisible(tester, query, 0);
        await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
        final expectedText = timeline.map((item) => item.text).join('\n\n');
        if (withSpeakers) {
          final reader = tester.widget<VirtualFullText>(
            find.byType(VirtualFullText),
          );
          expect(reader.text, expectedText);
          expect(reader.speakerLabels.values.whereType<String>(), isNotEmpty);
        } else {
          final reader = tester.widget<SearchableFullText>(
            find.byType(SearchableFullText),
          );
          expect(reader.paragraphs, isEmpty);
          final body = tester.widget<Text>(
            find.byKey(const Key('transcript-full-text-content')),
          );
          expect(body.data, expectedText);
        }
        expect(find.byKey(const Key('correct-speaker-count')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'search view switching preserves query hits and independent offsets',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          experience: FakeSessionExperienceGateway(
            timeline: _fullTextSearchTimeline(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      await tester.enterText(
        find.byKey(const Key('detail-search-field')),
        '目标',
      );
      await tester.pumpAndSettle();
      final timelineOffset = _detailScrollOffset(tester);
      expect(timelineOffset, greaterThan(0));
      await _switchSearchView(tester, 'fulltext');
      await tester.tap(find.byKey(const Key('detail-search-next')));
      await tester.pumpAndSettle();
      final fullTextOffset = _detailScrollOffset(tester);
      expect(fullTextOffset, greaterThan(1000));
      expect(find.text('2/2'), findsOneWidget);
      await _switchSearchView(tester, 'timeline');
      expect(_detailScrollOffset(tester), closeTo(timelineOffset, 1));
      expect(find.text('1/2'), findsOneWidget);
      await _switchSearchView(tester, 'fulltext');
      expect(_detailScrollOffset(tester), closeTo(fullTextOffset, 1));
      expect(find.text('2/2'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('detail-search-field')))
            .controller!
            .text,
        '目标',
      );
      _expectFullTextMatchVisible(tester, '目标', 1);
    },
  );

  testWidgets(
    'full text search uses displayed refinement and disables unverified audio',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final experience = FakeSessionExperienceGateway(
        refinementSnapshot: FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.ready,
          document: RefinedFullTextDocument(
            sessionId: 'session_2',
            modelId: senseVoiceFullTextModelId,
            fullText: '仅全文存在的词。再次提到仅全文。',
            sourceAudioSamples: 100000,
            sampleRate: 16000,
            createdAt: DateTime.utc(2026, 8, 31),
            segments: const [],
            initializationMs: 0,
            decodeMs: 0,
            realTimeFactor: 0,
            peakRssBytes: 0,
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
      await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      await tester.enterText(
        find.byKey(const Key('detail-search-field')),
        '仅全文',
      );
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      expect(find.text('已定位文字，暂无对应录音位置。'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('detail-search-play')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('detail-search-next')));
      await tester.pumpAndSettle();
      expect(find.text('2/2'), findsOneWidget);
      expect(experience.lastPlaybackSample, -1);
      final fullText = tester.widget<VirtualFullText>(
        find.byType(VirtualFullText),
      );
      expect(fullText.text, startsWith('仅全文存在的词。再次提到仅全文。'));
      expect(fullText.attachments.every((a) => a.unplaced), isTrue);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 336);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail-search-next')).hitTestable(),
        findsOneWidget,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('detail-search-play')))
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('full text search updates in place when refinement completes', (
    tester,
  ) async {
    final completion = Completer<FullTextRefinementSnapshot>();
    final timeline = [
      TimelineItem.fromMap({
        'kind': 'transcript',
        'segmentId': 'refining_full',
        'sampleOffset': 16053,
        'endSample': 32053,
        'text': '实时关键词',
      }),
    ];
    final experience = FakeSessionExperienceGateway(
      timeline: timeline,
      refinementFuture: completion.future,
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
    await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
    const query = '关键词';
    await tester.enterText(find.byKey(const Key('detail-search-field')), query);
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);
    final before = _detailScrollOffset(tester);
    completion.complete(
      FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument(
          sessionId: 'session_2',
          modelId: senseVoiceFullTextModelId,
          fullText: '精修关键词关键词',
          sourceAudioSamples: 32053,
          sampleRate: 16000,
          createdAt: DateTime.utc(2026, 8, 31),
          segments: const [],
          initializationMs: 0,
          decodeMs: 0,
          realTimeFactor: 0,
          peakRssBytes: 0,
          sourceTimelineFingerprint: sourceTimelineFingerprint(
            refinementTimelineSources(timeline),
          ),
          timelineProjection: const [
            RefinedTimelineSegment(
              segmentId: 'refining_full',
              startSample: 16053,
              endSample: 32053,
              refinedText: '精修关键词关键词',
              fallback: false,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    expect(_detailScrollOffset(tester), closeTo(before, 1));
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('detail-search-field')))
          .decoration!
          .labelText,
      '搜索全文',
    );
    await tester.tap(find.byKey(const Key('detail-search-next')));
    await tester.pumpAndSettle();
    _expectFullTextMatchVisible(tester, query, 1);
    await tester.tap(find.byKey(const Key('detail-search-play')));
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 16053);
    expect(timeline.single.text, '实时关键词');
  });

  testWidgets('detail search revalidates hits when refinement completes', (
    tester,
  ) async {
    final completion = Completer<FullTextRefinementSnapshot>();
    final timeline = [
      TimelineItem.fromMap({
        'kind': 'transcript',
        'segmentId': 'updated',
        'sampleOffset': 16053,
        'endSample': 32000,
        'text': '实时关键词',
      }),
    ];
    final experience = FakeSessionExperienceGateway(
      timeline: timeline,
      refinementFuture: completion.future,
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
    await tapDetailMenuAction(tester, const Key('detail-search-toggle'));
    const query = '关键词';
    await tester.enterText(find.byKey(const Key('detail-search-field')), query);
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);
    completion.complete(
      FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument(
          sessionId: 'session_2',
          modelId: senseVoiceFullTextModelId,
          fullText: '更准确的关键词和另一个关键词',
          sourceAudioSamples: 32000,
          sampleRate: 16000,
          createdAt: DateTime.utc(2026, 8, 31),
          segments: const [],
          initializationMs: 0,
          decodeMs: 0,
          realTimeFactor: 0,
          peakRssBytes: 0,
          sourceTimelineFingerprint: sourceTimelineFingerprint(
            refinementTimelineSources(timeline),
          ),
          timelineProjection: const [
            RefinedTimelineSegment(
              segmentId: 'updated',
              startSample: 16053,
              endSample: 32000,
              refinedText: '更准确的关键词和另一个关键词',
              fallback: false,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    expect(timeline.single.text, '实时关键词');
    await tester.tap(find.byKey(const Key('detail-search-next')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail-search-play')));
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 16053);
    expect(experience.lastAnchorId, 'updated');
    expect(tester.takeException(), isNull);
  });
}

List<TimelineItem> _fullTextSearchTimeline() => List.generate(
  65,
  (index) => TimelineItem.fromMap({
    'kind': 'transcript',
    'segmentId': 'full_segment_$index',
    'sampleOffset': index * 16000 + 53,
    'endSample': (index + 1) * 16000 + 53,
    'text':
        '${index == 5 || index == 61 ? '目标' : '普通'}第$index段，'
        '${'用于验证长全文的原始文字。' * 3}',
  }),
);

Future<void> _switchSearchView(WidgetTester tester, String view) async {
  await tester.tap(find.byKey(const Key('detail-search-view-menu')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key('detail-search-view-$view')));
  await tester.pumpAndSettle();
}

double _detailScrollOffset(WidgetTester tester) => tester
    .widget<ListView>(
      find.descendant(
        of: find.byKey(const Key('product-session-detail')),
        matching: find.byType(ListView),
      ),
    )
    .controller!
    .offset;

void _expectFullTextMatchVisible(WidgetTester tester, String query, int index) {
  final virtual = find.byType(VirtualFullText);
  final Rect? rect;
  if (virtual.evaluate().isNotEmpty) {
    final text = tester.widget<VirtualFullText>(virtual).text;
    final range = searchTextRanges(text, query)[index];
    rect = tester.state<VirtualFullTextState>(virtual).matchRect(range);
  } else {
    final finder = find.byType(SearchableFullText);
    final text = tester.widget<SearchableFullText>(finder).text;
    final range = searchTextRanges(text, query)[index];
    rect = tester.state<SearchableFullTextState>(finder).matchRect(range);
  }
  expect(rect, isNotNull);
  final viewport = tester.getRect(
    find.byKey(const Key('product-session-detail')),
  );
  expect(rect!.top, greaterThanOrEqualTo(viewport.top));
  expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
}
