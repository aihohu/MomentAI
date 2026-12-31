import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/product_theme.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/ai.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

class _StreamProvider implements AiProvider {
  late StreamController<AiStreamEvent> events;
  int requests = 0;

  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) {
    requests++;
    events = StreamController<AiStreamEvent>();
    cancellation.onCancel(events.close);
    return events.stream;
  }
}

const _platforms = TargetPlatformVariant({
  TargetPlatform.iOS,
  TargetPlatform.android,
});

final _stop = find.byKey(const Key('ai-stop'));
final _list = find.descendant(
  of: find.byKey(const Key('product-session-detail')),
  matching: find.byType(ListView),
);

String _points(String label) => List.generate(
  24,
  (i) => '- $label ${i + 1} 讨论样品配色，下一轮评审前复核包装文字。',
).join('\n');

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _generate(WidgetTester tester) async {
  final button = find.byKey(const Key('ai-generate'));
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pump();
  await tester.pump();
}

List<TimelineItem> _transcript(List<(int, int, String)> rows) => [
  for (final (start, end, text) in rows)
    TimelineItem.fromMap({
      'kind': 'transcript',
      'segmentId': 'speech_$start',
      'sampleOffset': start * 16,
      'endSample': end * 16,
      'startMs': start,
      'endMs': end,
      'text': text,
    }),
];

Future<void> _open(
  WidgetTester tester,
  _StreamProvider provider,
  ShellAiDocument store, [
  FakeSessionExperienceGateway? gateway,
  int? width,
  String title = '新产品上市计划会议',
]) async {
  tester.view.physicalSize = Size(
    (width ?? 402).toDouble(),
    width == 320 ? 640 : 874,
  );
  if (width == 320) {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final service = AiServiceProfile(
    id: 'sample',
    name: 'Sample',
    apiKind: AiApiKind.openAiCompatible,
    baseUrl: 'https://example.invalid/v1',
    models: [AiModelProfile(id: 'text', name: 'Text', modelId: 'demo')],
  );
  final catalog = AiCredentialCatalog(
    services: [AiServiceCredentials(service, 'test-key')],
    defaultSummaryServiceId: service.id,
    defaultSummaryModelId: service.models.single.id,
  ).withRemoteProcessingConsent(granted: true);
  final theme = buildProductTheme(
    brightness: width == 320 ? Brightness.dark : Brightness.light,
  ).copyWith(platform: width == null ? null : TargetPlatform.iOS);
  await tester.pumpWidget(
    RepaintBoundary(
      key: acceptanceRenderBoundary,
      child: productTestApp(
        width == null
            ? FakeSessionRepository()
            : FakeSessionRepository(
                initialItems: [
                  sessionSummary(
                    id: 'session_2',
                    title: title,
                    startedAt: DateTime(2026, 8, 17, 21),
                    durationMs: gateway?.playbackDurationMs ?? 577774,
                  ),
                ],
              ),
        FakeCaptureGateway(),
        theme: frames == null ? theme : acceptanceTheme(theme),
        experience:
            gateway ??
            FakeSessionExperienceGateway(timeline: interviewTimeline()),
        aiServices: AiServices(
          credentials: ShellCredentials(catalog),
          provider: provider,
          documentStore: (_) => store,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _tap(tester, find.byKey(const Key('product-session-session_2')));
  await _tap(tester, find.byKey(const Key('detail-ai-summary-tab')));
  await _generate(tester);
}

final frames = Platform.environment['MOMENT_SUMMARY_GEOMETRY_OUTPUT'];

void main() {
  if (frames != null) setUpAll(loadAcceptanceFonts);
  for (final width in [402, 320]) {
    testWidgets('review a suspect stream then explicitly retry at $width', (
      tester,
    ) async {
      final provider = _StreamProvider();
      final store = ShellAiDocument();
      final transcript = ('店铺的设备维修计划需重新核对。' * 80).substring(0, 798);
      final gateway = FakeSessionExperienceGateway(
        playbackDurationMs: 205488,
        timeline: _transcript([(0, 205000, transcript)]),
      );
      await _open(tester, provider, store, gateway, width, '设备检修');
      const first = '## 录音标题\n不会采用的标题\n## 一句话结论\n我再读';
      final raw = ("$first指令。${'重新审视文本。根据用户指令，我需要分析提示词。' * 140}").substring(
        0,
        2518,
      );
      provider.events.add(const AiStreamEvent(text: first));
      await tester.pump();
      provider.events.add(AiStreamEvent(text: raw.substring(first.length)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.textContaining('重新审视文本', findRichText: true), findsNothing);
      expect(_stop, findsOneWidget);
      provider.events.add(
        const AiStreamEvent(finished: true, totalTokens: 2609),
      );
      await provider.events.close();
      await tester.pumpAndSettle();
      expect(find.text('总结结果异常'), findsOneWidget);
      expect(find.textContaining('重新审视文本', findRichText: true), findsNothing);
      expect(find.text('不会采用的标题'), findsNothing);
      expect(find.byKey(const Key('ai-generate')), findsNothing);
      if (frames != null) {
        final controller = tester.widget<ListView>(_list).controller!;
        debugPrint(
          'review width=$width extent=${controller.position.maxScrollExtent}',
        );
        await saveAcceptanceFrame(tester, frames!, width, 'review');
      }
      await _tap(tester, find.text('查看原文回答'));
      expect(
        tester
            .widget<SelectableText>(
              find.byKey(const Key('summary-raw-response')),
            )
            .data,
        raw,
      );
      await _tap(tester, find.byKey(const Key('summary-review-again')));
      expect(find.byKey(const Key('summary-raw-response')), findsNothing);
      expect(provider.requests, 1);
      await _generate(tester);
      expect(provider.requests, 2);
      const good = '## 录音标题\n设备检修计划\n## 一句话结论\n店铺需复核检修计划。';
      provider.events.add(const AiStreamEvent(text: good, finished: true));
      await provider.events.close();
      await tester.pumpAndSettle();
      expect(find.text('总结结果异常'), findsNothing);
      expect(
        find.textContaining('店铺需复核检修计划', findRichText: true),
        findsWidgets,
      );
      await _tap(tester, find.byTooltip(l10n.summaryActions));
      await _tap(tester, find.text(l10n.regenerate).last);
      await _generate(tester);
      provider.events.add(
        AiStreamEvent(text: raw, finished: true, totalTokens: 2609),
      );
      await provider.events.close();
      await tester.pumpAndSettle();
      expect(provider.requests, 3);
      expect(find.text('总结结果异常'), findsOneWidget);
      expect(
        find.textContaining('店铺需复核检修计划', findRichText: true),
        findsWidgets,
      );
      expect(find.textContaining('重新审视文本', findRichText: true), findsNothing);
      if (frames != null) {
        await saveAcceptanceFrame(tester, frames!, width, 'retained');
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a narrative reads as one paragraph at $width', (tester) async {
      final provider = _StreamProvider();
      const story =
          '经营了三十多年的修表店日渐冷清，老周准备关门回乡。'
          '一名女孩带着父亲留下的旧表前来求助。老周翻出合适的零件，连夜修好了表，只收了十块钱。'
          '女孩走后，他决定先把店开下去。';
      final gateway = FakeSessionExperienceGateway(
        playbackDurationMs: 113994,
        timeline: _transcript([(0, 109610, (story * 8).substring(0, 503))]),
      );
      await _open(
        tester,
        provider,
        ShellAiDocument(),
        gateway,
        width,
        '巷口的修表店',
      );
      provider.events.add(
        const AiStreamEvent(text: '## 录音标题\n巷口的修表店\n## 一句话结论\n$story'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final body = find.textContaining('连夜修好了表', findRichText: true);
      final before = tester.getRect(body.first);
      provider.events.add(const AiStreamEvent(finished: true));
      await provider.events.close();
      await tester.pumpAndSettle();
      expect(tester.getRect(body.first).height, before.height);
      expect(find.text(l10n.summaryTasks), findsNothing);
      if (frames != null) {
        await saveAcceptanceFrame(tester, frames!, width, 'narrative-end');
        final scroll = tester.widget<ListView>(_list).controller!;
        scroll.jumpTo(0);
        await tester.pumpAndSettle();
        await saveAcceptanceFrame(tester, frames!, width, 'narrative');
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('separate prices and the follow-up meeting at $width', (
      tester,
    ) async {
      final provider = _StreamProvider();
      final store = ShellAiDocument();
      const schedule = '下周二下午3点在第二会议室开会';
      const response =
          '## 录音标题\n新品上市筹备会议\n## 一句话结论\n'
          '5月18日正式上市，5月10日仅内部试销。\n'
          '## 主要结论\n- 「正式售价 259 元」，「首发优惠 229 元」。\n'
          '## 关键要点\n- 仓库 3500 件，门店 1000 件，预留 500 件。\n- 「推广预算 8 万元」。\n'
          '## 待办任务\n- 检查包装设计、生产进度和市场推广方案。\n'
          '## 待定事项\n- 暂未决定是否补货。\n'
          '## 下次会议安排\n- 「$schedule」。';
      final gateway = FakeSessionExperienceGateway(
        playbackDurationMs: 205488,
        timeline: _transcript([
          (0, 34000, '今天把上市前的事情定下来。'),
          (35000, 38000, '最终决定将上市时间调整为8月15号。'),
          (38000, 40000, '呃，调整为5月18号。'),
          (40000, 48000, '5月10号仅作为内部试销售日期。'),
          (54000, 56500, '正式售价 259 元，'),
          (64850, 68500, '首发优惠 229 元。'),
          (72000, 101000, '仓库4000件，不对，改成3500件。门店1000件，预留500件。'),
          (104000, 117000, '推广预算 8 万元。暂未决定是否补货。'),
          (192000, 205000, '$schedule，检查包装设计、生产进度和市场推广方案。'),
        ]),
      );
      await _open(tester, provider, store, gateway, width, '新品上市筹备会议');
      provider.events.add(const AiStreamEvent(text: response));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final layout = find.byKey(const Key('ai-summary-structured'));
      expect(layout, findsOneWidget);
      expect(find.text('下次会议安排'), findsOneWidget);
      final link = find.widgetWithText(
        TextButton,
        '${l10n.summaryPlaySource} 03:12',
      );
      expect(tester.widget<TextButton>(link).enabled, isFalse);
      provider.events.add(const AiStreamEvent(finished: true));
      await provider.events.close();
      await tester.pumpAndSettle();
      expect(layout, findsOneWidget);
      expect(find.text('下次会议安排'), findsOneWidget);
      expect(tester.widget<TextButton>(link).enabled, isTrue);
      if (frames != null) {
        await saveAcceptanceFrame(tester, frames!, width, 'next-meeting');
      }
      expect(find.textContaining(schedule, findRichText: true), findsWidgets);
      expect(find.textContaining('暂未决定是否补货', findRichText: true), findsWidgets);
      expect(find.textContaining(l10n.summaryPlaySource), findsNWidgets(4));
      for (final (time, expected) in [
        ('00:54', 54000),
        ('01:04', 64850),
        ('01:44', 104000),
        ('03:12', 192000),
      ]) {
        final button = find.textContaining(time);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        final scroll = tester.widget<ListView>(_list).controller!;
        final before = scroll.offset;
        if (frames != null && expected == 54000) {
          await saveAcceptanceFrame(tester, frames!, width, 'prices');
        }
        await tester.tap(button);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(gateway.current.positionSample, expected * 16);
        expect(scroll.offset, closeTo(before, 1));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a story has no placeholder meeting sections at $width', (
      tester,
    ) async {
      final provider = _StreamProvider();
      final store = ShellAiDocument();
      const title = '晚归的小船';
      const response =
          '## 录音标题\n$title\n## 一句话结论\n灯塔熄灭后，小渔船跟着岸上的灯火回到港口。\n'
          '## 主要结论\n无已确认的决定事项（此为叙事记录）。\n'
          '## 关键要点\n- 风浪越来越大，船上的人一度看不清方向。\n'
          '## 待办任务\n无明确待办任务。\n'
          '## 待定事项\n无尚需确认的问题。';
      final gateway = FakeSessionExperienceGateway(
        playbackDurationMs: 106990,
        timeline: _transcript([
          (
            0,
            23000,
            '傍晚的海面原本平静得像一块玻璃。小渔船上堆着几个空木箱，水手们坐在船尾，听船长讲年轻时出海的事。远处有人正在收网，海鸟掠过浪尖，叫声一下就消失在风里。',
          ),
          (
            23000,
            50000,
            '海上突然起风，渔船上的人渐渐看不清方向。海水卷上甲板，把最靠近船头的木箱冲倒了。船长让大家扶好栏杆，自己站到驾驶台前，眯着眼睛望向海岸。',
          ),
          (
            50000,
            83000,
            '灯塔熄灭了。水手们面面相觑，四周只剩下一片漆黑。忽然，最年轻的水手发现左前方有一点橘红色的亮光。那是岸边小饭馆的灯，接着，几扇熟悉的窗户也亮了起来。',
          ),
          (
            83000,
            106000,
            '船长把船头朝亮光的方向调了一点，紧盯着那几扇窗户。他们靠着岸上的灯火，终于把船开回了港口。码头上的人跑过来帮忙系好缆绳，船长在风里松了一口气。',
          ),
        ]),
      );
      await _open(tester, provider, store, gateway, width, title);
      provider.events.add(const AiStreamEvent(text: response));
      provider.events.add(const AiStreamEvent(finished: true));
      await provider.events.close();
      await tester.pumpAndSettle();
      if (frames != null) {
        tester.widget<ListView>(_list).controller!.jumpTo(0);
        await tester.pumpAndSettle();
        await saveAcceptanceFrame(tester, frames!, width, 'story');
      }
      expect(store.last!.runs.single.text, response);
      expect(find.text(l10n.keyPoints419), findsOneWidget);
      for (final heading in [
        l10n.conclusions420,
        l10n.summaryTasks,
        l10n.summaryOpenQuestions,
      ]) {
        expect(find.text(heading), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('stream to saved reading geometry at $width', (tester) async {
      final provider = _StreamProvider();
      final store = ShellAiDocument();
      const data = [
        (67, '上市日期改为下周五'),
        (105, '正式售价 179 元，'),
        (115, '首发优惠 159 元'),
        (138, '首批生产 3000 件'),
        (166, '线上 1800 件，线下 1000 件，备用 200 件'),
        (192, '推广预算 6 万元'),
        (520, '确认保修一年'),
      ];
      final gateway = FakeSessionExperienceGateway(
        playbackDurationMs: 577774,
        timeline: [
          for (final (time, text) in data)
            TimelineItem.fromMap({
              'kind': 'transcript',
              'segmentId': 'speech_$time',
              'sampleOffset': time * 16000,
              'endSample': (time + 10) * 16000,
              'startMs': time * 1000,
              'endMs': (time + 10) * 1000,
              'text': text,
            }),
        ],
      );
      final phases = <String>[];
      SummaryInvocation.observer = (name, _) => phases.add(name);
      addTearDown(() => SummaryInvocation.observer = null);
      await _open(tester, provider, store, gateway, width);
      final scroll = tester.widget<ListView>(_list).controller!;
      Future<void> chunk(String text) async {
        provider.events.add(AiStreamEvent(text: text));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump();
      }

      await chunk('##');
      expect(find.textContaining('##', findRichText: true), findsNothing);
      expect(phases, isNot(contains('visible')));
      await chunk(' 录音标题\n新产品上市计划会议\n## 一句话结论\n');
      expect(phases, isNot(contains('visible')));
      await chunk('**下周五');
      expect(find.textContaining('**', findRichText: true), findsNothing);
      expect(find.textContaining('下周五', findRichText: true), findsWidgets);
      expect(phases, contains('visible'));
      await chunk(
        '**上市，首批生产 3000 件。\n## 主要结论\n'
        '- 「正式售价 179 元，首发优惠 159 元」。\n'
        '- 「确认保修一年」。\n## 关键要点\n'
        '- 「线上 1800 件，线下 1000 件，备用 200 件」。\n'
        '- 「推广预算 6 万元」。',
      );
      await chunk(
        '\n## 待办任务\n- **小陈** · 周三前核对发货清单。\n'
        '- **小林** · 周四前上线活动页面。\n',
      );
      if (frames != null) {
        await saveAcceptanceFrame(tester, frames!, width, 'stream');
      }
      final paragraph = find.byKey(const Key('ai-summary-structured'));
      expect(paragraph, findsOneWidget);
      final pos = scroll.position;
      expect(pos.maxScrollExtent, greaterThan(0));
      expect(pos.extentAfter, lessThan(1));
      final buttons = find.ancestor(
        of: find.textContaining(l10n.summaryPlaySource),
        matching: find.bySubtype<TextButton>(),
      );
      expect(buttons, findsNWidgets(4));
      expect(
        tester
            .widgetList<TextButton>(buttons)
            .every((b) => b.onPressed == null),
        isTrue,
      );
      final first = tester.getSize(paragraph).height;
      await tester.timedDragFrom(
        tester.getCenter(_list),
        const Offset(0, 96),
        const Duration(milliseconds: 500),
      );
      for (var i = 0; i < 20 && pos.isScrollingNotifier.value; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(pos.isScrollingNotifier.value, isFalse);
      final reading = pos.pixels;
      expect(pos.extentAfter, greaterThan(5));
      await chunk('- **小王** · 周五前核对保修条款。\n');
      expect(pos.pixels, closeTo(reading, 1));
      scroll.jumpTo(pos.maxScrollExtent);
      await tester.pump();
      await chunk('## 待定事项\n- 备用库存何时启用？');
      expect(tester.getSize(paragraph).height, greaterThan(first));
      expect(pos.extentAfter, lessThan(1));
      final prev = pos.maxScrollExtent;
      final height = tester.getSize(paragraph).height;
      if (frames != null) {
        await saveAcceptanceFrame(tester, frames!, width, 'stream-tail');
      }
      await tester.pump();
      provider.events.add(const AiStreamEvent(finished: true));
      await provider.events.close();
      await tester.pumpAndSettle();
      if (frames != null) {
        await saveAcceptanceFrame(tester, frames!, width, 'saved');
        debugPrint(
          'width=$width height=$height->${tester.getSize(paragraph).height} extent=$prev->${pos.maxScrollExtent} remaining=${pos.extentAfter}',
        );
      }
      expect(find.textContaining(l10n.summaryPlaySource), findsNWidgets(4));
      expect(
        tester
            .widgetList<TextButton>(buttons)
            .every((b) => b.onPressed != null),
        isTrue,
      );
      expect(phases.where((s) => s == 'visible'), hasLength(1));
      expect(pos.extentAfter, lessThan(1));
      expect((pos.maxScrollExtent - prev).abs(), lessThan(2));
      expect(tester.takeException(), isNull);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      if (frames != null) {
        await saveAcceptanceFrame(tester, frames!, width, 'first');
      }
      final price = find.textContaining('01:45');
      await tester.ensureVisible(price);
      await tester.pumpAndSettle();
      await tester.tap(price);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(gateway.current.positionSample, 105 * 16000);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('headline retains its verified source across a line break', (
    tester,
  ) async {
    final provider = _StreamProvider();
    final store = ShellAiDocument();
    final gateway = FakeSessionExperienceGateway(
      playbackDurationMs: 65000,
      timeline: _transcript([
        (18000, 20000, '回到码头时，'),
        (20000, 24000, '灯塔又亮了。'),
      ]),
    );
    await _open(tester, provider, store, gateway, 402, '灯塔');
    const response = '## 录音标题\n灯塔\n## 一句话结论\n「回到码头时，\n灯塔又亮了。」';
    provider.events.add(const AiStreamEvent(text: response));
    provider.events.add(const AiStreamEvent(finished: true));
    await provider.events.close();
    await tester.pumpAndSettle();
    expect(store.last!.runs.single.citations.single.startSample, 18 * 16000);
    expect(find.textContaining(l10n.summaryPlaySource), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'saved summary plays a verified quote at its exact segment without leaving the summary',
    (tester) async {
      final provider = _StreamProvider();
      final store = ShellAiDocument();
      final gateway = FakeSessionExperienceGateway(
        playbackDurationMs: 65000,
        timeline: interviewTimeline(),
      );
      await _open(tester, provider, store, gateway);
      final text =
          '## ${l10n.aiSuggestedRecordingTitle}\n配置访谈\n## ${l10n.keyTakeaway}\n「走到第二步时」，讨论配置。「先确认配置流程」。\n## 关键要点\n- 「有人记得服务商」，但称呼不同。';
      provider.events.add(AiStreamEvent(text: text));
      provider.events.add(const AiStreamEvent(finished: true));
      await provider.events.close();
      await tester.pumpAndSettle();
      final saved = AiDocument.fromMap(
        store.last!.toMap(),
        'session_2',
      ).runs.single;
      expect(saved.citations.single.startSample, 18 * 16000);
      final play = find.textContaining(l10n.summaryPlaySource);
      expect(play, findsOneWidget);
      expect(saved.summaryContentFingerprint, isNotEmpty);
      await tapDetailMenuAction(tester, const Key('rename-product-session'));
      await tester.enterText(
        find.byKey(const Key('rename-product-session-input')),
        '访谈改名',
      );
      await _tap(tester, find.byKey(const Key('save-product-session-name')));
      expect(find.text('访谈改名'), findsOneWidget);
      expect(
        find.text(l10n.theRecordingTextOrSpeakersHaveChanged),
        findsNothing,
      );
      expect(play, findsOneWidget);
      await tester.ensureVisible(play);
      await tester.pumpAndSettle();
      final offset = tester.widget<ListView>(_list).controller!.offset;
      await tester.tap(play);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(gateway.current.positionSample, 18 * 16000);
      expect(find.byKey(const Key('ai-summary-structured')), findsOneWidget);
      expect(
        tester.widget<ListView>(_list).controller!.offset,
        closeTo(offset, 1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: _platforms,
  );

  testWidgets(
    'summary body scrolls after completion and during regeneration',
    (tester) async {
      final provider = _StreamProvider();
      final store = ShellAiDocument();
      await _open(tester, provider, store);
      final text =
          '## ${l10n.keyTakeaway}\n访谈结论\n'
          '## ${l10n.overview}\n样品评审。\n'
          '## ${l10n.keyPoints419}\n${_points('设计要点')}\n'
          '## ${l10n.conclusions420}\n- 下周继续评审。';
      provider.events.add(AiStreamEvent(text: text));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      final controller = tester.widget<ListView>(_list).controller!;
      // Return to an earlier item and check that both more output and
      // the saved layout leave it exactly where the reader put it.
      controller.jumpTo(400);
      await tester.pump();
      const tail = '\n- 最后一项不影响上方正在阅读的段落。';
      provider.events.add(const AiStreamEvent(text: tail));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(controller.offset, closeTo(400, 1));
      provider.events.add(const AiStreamEvent(finished: true));
      await provider.events.close();
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(400, 1));
      expect(store.last!.runs.single.text, text + tail);
      expect(_stop, findsNothing);
      final line = find
          .byWidgetPredicate(
            (widget) =>
                widget is EditableText &&
                widget.controller.text.contains('设计要点'),
          )
          .hitTestable()
          .first;
      Future<void> dragBody() async {
        final before = controller.offset;
        await tester.timedDrag(
          line,
          const Offset(0, -150),
          const Duration(milliseconds: 250),
        );
        await tester.pump();
        expect(controller.offset, greaterThan(before + 50));
      }

      await dragBody();
      await tester.pumpAndSettle();
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final paragraph = tester.state<EditableTextState>(line);
      paragraph.selectAll(SelectionChangedCause.toolbar);
      paragraph.copySelection(SelectionChangedCause.toolbar);
      await tester.pumpAndSettle();
      expect(copied, contains('设计要点'));
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      await _tap(tester, find.byTooltip(l10n.summaryActions));
      await _tap(tester, find.text(l10n.regenerate));
      await _generate(tester);
      controller.jumpTo(400);
      await tester.pump();
      await dragBody();
      expect(_stop.hitTestable(), findsOneWidget);
      await tester.tap(_stop);
      await tester.pumpAndSettle();
      expect(store.last!.runs.first.text, text + tail);
      expect(store.last!.runs.last.status, AiRunStatus.interrupted);
    },
    variant: _platforms,
  );

  testWidgets(
    'stopping a runaway answer preserves the partial response folded',
    (tester) async {
      final provider = _StreamProvider();
      final store = ShellAiDocument();
      await _open(tester, provider, store);
      final raw = '我需要分析提示词。重新审视文本。再读指令。' * 25;
      provider.events.add(AiStreamEvent(text: raw));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(_stop.hitTestable(), findsOneWidget);
      await tester.tap(_stop);
      await tester.pumpAndSettle();
      expect(store.last!.runs.last.status, AiRunStatus.interrupted);
      expect(store.last!.runs.last.text, raw);
      expect(find.textContaining('重新审视文本', findRichText: true), findsNothing);
      expect(find.text('查看原文回答'), findsOneWidget);
      expect(provider.requests, 1);
    },
  );

  testWidgets(
    'stop stays reachable and saves even the latest partial text',
    (tester) async {
      final provider = _StreamProvider();
      final store = ShellAiDocument();
      await _open(tester, provider, store);
      final initialStop = tester.getCenter(_stop);
      const first = '访谈摘要';
      provider.events.add(const AiStreamEvent(text: first));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.textContaining(first, findRichText: true), findsWidgets);
      final body = '\n\n${_points('讨论事项')}';
      provider.events.add(AiStreamEvent(text: body));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final preview = find.textContaining('讨论事项', findRichText: true);
      expect(preview, findsNothing);
      await tester.pump(const Duration(milliseconds: 130));
      expect(preview, findsWidgets);
      expect(find.byKey(const Key('ai-markdown-content')), findsNothing);
      final controller = tester.widget<ListView>(_list).controller!;
      controller.jumpTo(0);
      await tester.pump();
      final visibleBody = tester
          .getRect(preview.first)
          .intersect(tester.getRect(_list));
      expect(visibleBody.height, greaterThan(150));
      final before = controller.offset;
      await tester.timedDragFrom(
        visibleBody.center,
        const Offset(0, -150),
        const Duration(milliseconds: 250),
      );
      await tester.pump();
      expect(controller.offset, greaterThan(before + 50));
      expect(_stop.hitTestable(), findsOneWidget);
      expect(tester.getCenter(_stop), initialStop);
      const tail = '\n最后收到的内容';
      provider.events.add(const AiStreamEvent(text: tail));
      await tester.pump();
      expect(find.textContaining('最后收到的内容', findRichText: true), findsNothing);
      await tester.tap(_stop);
      await tester.pumpAndSettle();
      final run = store.last!.runs.single;
      expect(run.status, AiRunStatus.interrupted);
      expect(run.text, '$first$body$tail');
      expect(_stop, findsNothing);
    },
    variant: _platforms,
  );
}
