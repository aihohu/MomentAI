import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_presets.dart' show AiRegionPolicy;
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/ai/ai_session_engine.dart';
import 'package:momentai/core/ai/summary_diagnostics.dart'
    show markSummaryVisible;
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/recording_summary_text.dart';

import 'support/product/ai.dart';

const _url = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
const _model = 'qwen3.8-flash';
const _facts = [
  '正式售价 179 元',
  '首发优惠 159 元',
  '首批生产 3000 件',
  '线上 1800 件',
  '线下 1000 件',
  '备用 200 件',
  '推广预算 6 万元',
];
const _decisions = '正式售价 179 元，首发优惠 159 元。';
const _plan = '首批生产 3000 件，线上 1800 件，线下 1000 件，备用 200 件。';
const _expected =
    '## 录音标题\n'
    '新品上市与渠道分配\n'
    '## 一句话结论\n'
    '新品下周五上市。\n'
    '## 简短概览\n'
    '已确定首发价格和渠道分配，门店展示方案待确认。\n'
    '## 主要结论\n'
    '- $_decisions\n'
    '- $_plan\n'
    '## 关键要点\n'
    '- 推广预算 6 万元，不含运输费。\n'
    '## 待办任务\n'
    '- 小林 · 提交排产单 · 周三前\n'
    '- 小陈 · 核对库存 · 周四前\n'
    '## 待定事项\n'
    '- 门店是否增加展示区？';

// Synthetic transport. No network access, no real customer data or account.
class _Stream implements AiHttpTransport {
  _Stream({
    this.interrupt = false,
    this.burst = false,
    this.answer = _expected,
  });
  final String answer;
  final bool burst;
  final bool interrupt;
  final bodies = <Map<String, dynamic>>[];

  @override
  Future<AiHttpResponse> post(
    Uri uri,
    Map<String, String> headers,
    String body,
  ) async {
    bodies.add(jsonDecode(body) as Map<String, dynamic>);
    return AiHttpResponse(200, 'text/event-stream', _chunks());
  }

  Stream<List<int>> _chunks() async* {
    for (final delta in [
      {'reasoning_content': 'private-reasoning'},
      if (burst)
        for (final rune in answer.runes) {'content': String.fromCharCode(rune)}
      else
        for (final line in answer.split('\n')) {'content': '$line\n'},
    ]) {
      final part = jsonEncode({
        'choices': [
          {'index': 0, 'delta': delta},
        ],
      });
      yield utf8.encode('data: $part\n\n');
    }
    if (interrupt) return;
    yield utf8.encode(
      'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n\n',
    );
    yield utf8.encode(
      'data: {"choices":[],"usage":{"prompt_tokens":1234,"completion_tokens":300,"completion_tokens_details":{"reasoning_tokens":0},"total_tokens":1534}}\n\ndata: [DONE]\n\n',
    );
  }

  @override
  void close() {}
}

AiProvider _provider(_Stream stream) => PolicyCheckedAiProvider(
  RoutingAiProvider(
    openAiCompatible: ChatCompletionsAiProvider(transportFactory: () => stream),
  ),
  const AiRegionPolicy(),
);

Future<Map<String, dynamic>> _wire({
  String url = _url,
  String model = _model,
  String? preset,
  bool summary = true,
}) async {
  final stream = _Stream();
  final config = AiConfiguration(
    baseUrl: url,
    model: model,
    modelName: _model,
    presetId: preset,
  );
  await _provider(stream)
      .generate(
        AiCredentials(config, 'mock'),
        const [AiMessage('user', '## 录音标题')],
        AiCancellation(),
        summary: summary ? SummaryInvocation.start('test') : null,
      )
      .drain<void>();
  return stream.bodies.single;
}

class _Store extends ShellAiDocument {
  _Store(this.retry);
  bool retry;
  @override
  Future<void> save(AiDocument value) async {
    if (retry && value.runs.last.status == AiRunStatus.complete) {
      retry = false;
      throw StateError('test write error');
    }
    await super.save(value);
  }
}

// Isolated replay through the same request builder and streaming protocol.
// The scripted result is a fixture. No extraction score is inferred from it.
Future<(AiPreparedRequest, String)> _replay(
  AiSourceSnapshot source,
  String answer,
) async {
  final request = AiPreparedRequest.create(
    configuration: AiConfiguration(baseUrl: _url, model: _model),
    kind: AiRunKind.summary,
    document: AiDocument(source.sessionId, const []),
    source: source,
  );
  final stream = _Stream(answer: answer);
  final events = await _provider(stream)
      .generate(
        AiCredentials(request.configuration, 'mock'),
        request.messages,
        AiCancellation(),
        summary: SummaryInvocation.start('synthetic'),
      )
      .toList();
  expect(events.last.finished, isTrue);
  final body = stream.bodies.single;
  expect(body['enable_thinking'], isFalse);
  expect(body['stream'], isTrue);
  final messages = body['messages'] as List;
  expect(messages, hasLength(3));
  expect(messages[1]['content'], contains(jsonEncode(source.payload)));
  expect(messages[2]['content'], request.messages.last.content);
  final response = events.map((e) => e.text).join().trim();
  expect(response, answer);
  expect(response, isNot(contains('private-reasoning')));
  return (request, response);
}

void main() {
  const adjustment = '最终决定将发售日调整为8月15号。呃，调整为5月18号。5月10号仅做内部试销。';
  const regular = '正式售价259元';
  const launch = '首发优惠229元';
  const close = '下周二下午3点在第二会议室复盘包装设计、生产进度、市场推广方案。';
  const revised = '仓库原报4000件，改成3500件，门店1000件，预留500件。推广预算8万元。';
  const fixedText = '$adjustment$revised$regular$launch$close';
  final meeting = AiSourceSnapshot(
    sessionId: 'demo',
    title: 'Record',
    text:
        adjustment +
        revised +
        ('方案A分区陈列，方案B集中体验。' * 60).substring(0, 798 - fixedText.length) +
        regular +
        launch +
        close,
    textLayer: 'original',
    hasGaps: false,
    segments: const [
      AiSourceSegment(
        segmentId: 'first',
        startSample: 54000 * 16,
        endSample: 56500 * 16,
        text: regular,
      ),
      AiSourceSegment(
        segmentId: 'second',
        startSample: 64850 * 16,
        endSample: 67500 * 16,
        text: launch,
      ),
    ],
  );
  test(
    'preserve a corrected date, trial date, two distinct prices and full meeting close on replay',
    () async {
      expect(meeting.text.runes, hasLength(798));
      const answer =
          '## 录音标题\n渠道发售安排\n## 一句话结论\n5月18日正式上市，5月10日仅内部试销。\n'
          '## 主要结论\n- 「$regular」和「$launch」。\n'
          '## 关键要点\n- 仓库3500件，门店1000件，预留500件。推广预算8万元。\n'
          '## 待办任务\n- $close';
      final (request, response) = await _replay(meeting, answer);
      final parsed = RecordingSummaryText.tryParse(response)!;
      expect(parsed.headline, contains('5月18日正式上市'));
      expect(parsed.headline, contains('5月10日仅内部试销'));
      expect(parsed.headline, isNot(contains('8月15')));
      expect(parsed.tasks, '- $close');
      for (final fact in ['3500件', '1000件', '500件', '8万元']) {
        expect(parsed.keyPoints, contains(fact));
      }
      final cues = request.resolveCitations(response);
      expect(cues.map((c) => c.startSample), [54000 * 16, 64850 * 16]);
      for (final message in [request.messages.first, request.messages.last]) {
        expect(message.content, isNot(contains(RegExp('5月18|259|3500|第二会议室'))));
      }
    },
  );

  test(
    'the SSE transport separates reasoning from a 2518-character answer containing analysis',
    () async {
      const intro = '## 录音标题\n发布安排\n## 一句话结论\n';
      final analysis = ('我再读一遍指令，重新审视文本。' * 200).substring(
        0,
        2518 - intro.length,
      );
      final (_, response) = await _replay(meeting, intro + analysis);
      expect(response.runes, hasLength(2518));
      expect(response, contains(analysis));
    },
  );

  test(
    'two proposed dates without a decision stay unresolved in both languages',
    () async {
      final previous = applicationLocale;
      addTearDown(() => setApplicationLocale(previous));
      for (final (language, transcript, answer, takeaway) in [
        (
          'zh',
          '原先考虑8月15号，有人提议5月18号，尚未决定。',
          '## 录音标题\n活动时间讨论\n## 一句话结论\n活动日期待确认。',
          '活动日期待确认。',
        ),
        (
          'en',
          'We considered August 15. May 18 was suggested. No decision yet.',
          '## Recording title\nEvent schedule\n## Key takeaway\nThe event date is undecided.',
          'The event date is undecided.',
        ),
      ]) {
        setApplicationLanguage(language);
        final source = AiSourceSnapshot(
          sessionId: 'example',
          title: 'Record',
          text: transcript,
          textLayer: 'original',
          hasGaps: false,
        );
        final (_, response) = await _replay(source, answer);
        expect(RecordingSummaryText.tryParse(response)!.headline, takeaway);
      }
    },
  );

  test(
    'exact hybrid models and official shared or workspace Chat Completions URLs only',
    () async {
      for (final url in [
        _url,
        '$_url/chat/completions',
        'https://dashscope-intl.aliyuncs.com/compatible-mode/v1',
        'https://ws-demo.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/',
        'https://ws-demo.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1',
      ]) {
        final body = await _wire(url: url);
        expect(body['enable_thinking'], false);
        expect(body['stream'], true);
        expect(
          body.keys,
          unorderedEquals(['stream', 'model', 'messages', 'enable_thinking']),
        );
      }
      for (final model in [
        'qwen4-max',
        'qwen3.7-plus',
        'qwen3.6-flash',
        'qwen3.5-flash',
      ]) {
        expect((await _wire(model: model))['enable_thinking'], false);
      }
      for (final url in [
        'https://proxy.example.test/compatible-mode/v1',
        'https://dashscope.aliyuncs.com.example.test/compatible-mode/v1',
        'https://ws-demo.xx-unknown.maas.aliyuncs.com/compatible-mode/v1',
        'https://trial.cn-beijing.maas.aliyuncs.com/compatible-mode/v1',
        'https://dashscope.aliyuncs.com:8443/compatible-mode/v1',
        'https://dashscope.aliyuncs.com/api/v1',
      ]) {
        expect(
          await _wire(url: url, preset: 'dashscope'),
          isNot(contains('enable_thinking')),
        );
      }
      for (final model in [
        'qwen3.8-2.4t-a95b',
        'qwen3.7-max-preview',
        'qwen3.8-flash-alt',
        'other',
      ]) {
        expect(await _wire(model: model), isNot(contains('enable_thinking')));
      }
      expect(await _wire(preset: 'custom'), isNot(contains('enable_thinking')));
      expect(await _wire(summary: false), isNot(contains('enable_thinking')));
    },
  );

  for (final mode in ['normal', 'retry', 'interrupt', 'burst']) {
    test(
      'meeting transport, diagnostics and source integrity ($mode)',
      () async {
        final stream = _Stream(
          interrupt: mode == 'interrupt',
          burst: mode == 'burst',
        );
        final store = _Store(mode == 'retry');
        final metrics = <(String, Map<String, int>)>[];
        SummaryInvocation.observer = (phase, values) =>
            metrics.add((phase, values));
        addTearDown(() => SummaryInvocation.observer = null);
        final catalog = AiCredentialCatalog(
          services: [
            AiServiceCredentials(
              AiServiceProfile(
                id: 'service',
                name: 'demo',
                apiKind: AiApiKind.openAiCompatible,
                baseUrl: _url,
                models: [
                  AiModelProfile(
                    id: 'model',
                    name: 'custom display',
                    modelId: _model,
                    includeUsage: true,
                  ),
                ],
              ),
              'test-key',
            ),
          ],
          defaultSummaryServiceId: 'service',
          defaultSummaryModelId: 'model',
        );
        final engine = AiSessionEngine(
          sessionId: 'demo-session',
          provider: _provider(stream),
          credentialStore: ShellCredentials(catalog),
          documentStore: store,
        );
        addTearDown(engine.dispose);
        await engine.load();
        const start = '刚才说的 199 元不对，更正一下。$_decisions$_plan';
        const end = '推广预算 6 万元，不含运输费。下周五上市。小林周三前提交排产单，小陈周四前核对库存。门店是否增加展示区还没定。';
        final sourceText =
            start +
            ('继续核对渠道的安排。' * 260).substring(
              0,
              2337 - start.length - end.length,
            ) +
            end;
        expect(sourceText.runes.length, 2337);
        AiSourceSnapshot source(String text) => AiSourceSnapshot(
          sessionId: 'demo-session',
          title: 'Private title',
          text: text,
          textLayer: 'original',
          hasGaps: false,
        );
        await expectLater(
          engine.prepare(source('  '), AiRunKind.summary),
          throwsA(isA<AiFailure>()),
        );
        expect(stream.bodies, isEmpty);
        final request = await engine.prepare(
          source(sourceText),
          AiRunKind.summary,
        );
        var notifications = 0;
        final listener = engine.changes.listen((_) => notifications++);
        await engine.run(request, consent: true);
        await listener.cancel();
        if (stream.burst) {
          expect(notifications, lessThan(_expected.length ~/ 4));
        }
        final body = stream.bodies.single;
        final messages = body['messages'] as List;
        expect(body['enable_thinking'], false);
        expect(body['stream_options'], {'include_usage': true});
        expect(messages.length, 3);
        expect(messages[1]['content'], contains(sourceText));
        expect(metrics.first.$1, 'request');
        expect(metrics[1].$1, 'response');
        if (stream.interrupt) {
          expect(store.last!.runs.single.status, AiRunStatus.failed);
          expect(store.last!.runs.single.text.trim(), _expected);
          expect(metrics.last.$1, 'failed');
          expect(latestRecordingSummary(store.last!), isNull);
          return;
        }
        if (mode == 'retry') {
          expect(metrics.last.$1, 'saveFailed');
          expect(engine.dirty, true);
          await engine.retrySave();
        }
        expect(stream.bodies, hasLength(1));
        final run = store.last!.runs.single;
        expect(run.totalTokens, 1534);
        expect(run.text.trim(), _expected);
        expect(run.text, isNot(contains('private-reasoning')));
        final parsed = latestRecordingSummary(store.last!)!;
        expect(parsed.suggestedTitle, '新品上市与渠道分配');
        expect(parsed.preview, '已确定首发价格和渠道分配，门店展示方案待确认。');
        expect(parsed.tasks.split('\n'), hasLength(2));
        expect(parsed.openQuestions, contains('展示区'));
        for (final fact in _facts) {
          expect(sourceText, contains(fact));
          expect('${parsed.conclusions}\n${parsed.keyPoints}', contains(fact));
        }
        expect(metrics.map((e) => e.$1), [
          'request',
          'response',
          'generated',
          if (mode == 'retry') 'saveFailed',
          'saved',
        ]);
        expect(metrics.last.$2, containsPair('reasoningTokens', 0));
        expect(metrics.last.$2, containsPair('inputTokens', 1234));
        expect(metrics.last.$2, containsPair('outputTokens', 300));
        markSummaryVisible(run.id);
        markSummaryVisible(run.id);
        expect(metrics.where((e) => e.$1 == 'visible'), hasLength(1));
        final times = metrics.map((e) => e.$2['elapsedMs']!).toList();
        expect(times, orderedEquals(times.toList()..sort()));
        for (final (_, values) in metrics) {
          expect(
            values.keys,
            everyElement(
              isIn([
                'sequence',
                'elapsedMs',
                'inputTokens',
                'outputTokens',
                'reasoningTokens',
                'totalTokens',
              ]),
            ),
          );
        }
      },
    );
  }
  test('extra headings retain their own bodies without inventing metadata', () {
    const lead = '## Recording title\nPlanning\n## Key takeaway\nShip in June.';
    const extra = '## Next steps\n- Friday\n- Monday\n## Agenda\n- Budget';
    final parsed = RecordingSummaryText.tryParse('$lead\n$extra')!;
    expect(parsed.additionalSections, [
      (heading: 'Next steps', body: '- Friday\n- Monday'),
      (heading: 'Agenda', body: '- Budget'),
    ]);
    expect(parsed.validTitle('old'), 'Planning');
    expect(parsed.preview, 'Ship in June.');
    expect(parsed.tasks, isEmpty);
    expect(RecordingSummaryText.tryParse('$extra\n$lead'), isNull);
    expect(RecordingSummaryText.tryParse('$lead\n$extra\n$extra'), isNull);
    expect(RecordingSummaryText.tryParse('$lead\n## Agenda'), isNull);
    expect(
      RecordingSummaryText.tryParse(
        '$lead\n## Age',
        preview: true,
      )!.additionalSections,
      isEmpty,
    );
  });

  test('meeting headings are optional, bilingual and parsed independently', () {
    const en =
        '## Recording title\nOn-site interviews\n## Key takeaway\nRetain the beta.\n'
        '## Action items\n- Kim · Send invitations\n## Open questions\n- Venue?';
    final parsed = RecordingSummaryText.tryParse(en)!;
    expect(parsed.tasks, contains('Kim'));
    expect(parsed.openQuestions, contains('Venue'));
    expect(parsed.conclusions, isEmpty);
    expect(RecordingSummaryText.tryParse('$en\n## 待办任务\n- 重复'), isNull);
    const story = '## 录音标题\n雨夜归途\n## 一句话结论\n雨停以后，爷爷才出门。';
    expect(RecordingSummaryText.tryParse(story)!.preview, '雨停以后，爷爷才出门。');
    const meta =
        '## 录音标题\n精修文字摘要\n## 一句话结论\n待定。\n'
        '## 简短概览\n本次记录为实时原文快照，正文中出现了提议。';
    final filtered = RecordingSummaryText.tryParse(meta)!;
    expect(filtered.validTitle('date'), isNull);
    expect(filtered.preview, '待定。');
    expect(filtered.overview, contains('快照'));
    expect(RecordingSummaryText.tryParse('## 一句话结论\n这是未完成的回复'), isNull);
  });

  test(
    'retain meeting details and request separate evidence without guessing',
    () {
      final previous = applicationLocale;
      addTearDown(() => setApplicationLocale(previous));
      AiPreparedRequest request(String text) => AiPreparedRequest.create(
        configuration: AiConfiguration(
          baseUrl: _url,
          model: _model,
          modelName: _model,
        ),
        kind: AiRunKind.summary,
        document: AiDocument('example', const []),
        source: AiSourceSnapshot(
          sessionId: 'example',
          title: 'Record',
          text: text,
          textLayer: 'original',
          hasGaps: false,
        ),
      );
      const schedule = '下周一上午10点开进度会，检查包装设计、生产进度和市场推广方案。';
      final meeting = '先核对包装。' * 60 + schedule;
      for (final (language, requirements) in [
        (
          'zh',
          [
            '负责人',
            '截止时间',
            '下次会议',
            '时间、地点和全部议题',
            '同一事项',
            '不同用途',
            '歧义写待确认',
            '不写推理',
            '不推断动机',
            '分段报价分别引',
            '仅会议按需追加',
            '6～16字',
            '访谈',
            '课程',
            '随想',
            '不推测',
          ],
        ),
        (
          'en',
          [
            'Owner',
            'deadline',
            'next meeting',
            'place and full agenda',
            'same item',
            'Separate purposes',
            'Proposals are not decisions',
            'Flag uncertainty',
            'No reasoning',
            'Never invent motives',
            'separate prices',
            'interviews',
            'lessons',
            'Never infer',
          ],
        ),
      ]) {
        setApplicationLanguage(language);
        final recording = request(meeting);
        expect(recording.messages, hasLength(3));
        expect(recording.messages[1].content, contains(meeting));
        final instructions =
            recording.messages.first.content + recording.messages.last.content;
        for (final term in requirements) {
          expect(instructions, contains(term));
        }
        final headings = language == 'zh'
            ? ['## 录音标题', '## 一句话结论']
            : ['## Recording title', '## Key takeaway'];
        final short = request(schedule);
        expect(short.messages.first.content, recording.messages.first.content);
        for (final prompt in [short, recording]) {
          final lines = prompt.messages.last.content.split('\n');
          expect(lines.where((line) => line.startsWith('## ')), headings);
        }
        expect(short.messages[1].content, contains(schedule));
        expect(
          short.messages.last.content,
          contains(language == 'zh' ? '任务、时间' : 'task, timing'),
        );
      }
    },
  );

  test(
    'only whole placeholder sections disappear, including in legacy summaries',
    () {
      const header = '## 录音标题\n新品上市筹备会议\n## 一句话结论\n暂不增加预算。';
      for (final text in [
        '无明确事项',
        '未提及。',
        '- 暂无任务',
        '**此为叙事记录。**',
        'No action items.',
        'Not mentioned',
      ]) {
        final parsed = RecordingSummaryText.tryParse(
          '$header\n## 待办任务\n$text',
        )!;
        expect(parsed.tasks, isEmpty);
        expect(parsed.headline, '暂不增加预算。');
      }
      const pending = '无明确待办任务，等待核价后再下单。';
      const issues = '- 未提及定价，仍需确认。';
      const decision = '- 不接受退款。';
      final result = RecordingSummaryText.tryParse(
        '$header\n## 待办任务\n$pending\n## 待定事项\n$issues\n## 主要结论\n$decision',
      )!;
      expect(result.tasks, pending);
      expect(result.conclusions, decision);
      expect(result.openQuestions, issues);
      const legacy =
          '## Key takeaway\nNo refunds.\n## Overview\nNot mentioned.\n## Key points\n- No back orders.\n## Conclusions\nNo confirmed decisions.';
      final old = RecordingSummaryText.tryParse(legacy)!;
      expect(old.preview, 'No refunds.');
      expect(old.conclusions, isEmpty);
      expect(old.keyPoints, '- No back orders.');
      final partial = '$header\n## 待办任务\n无明确待';
      expect(
        RecordingSummaryText.tryParse(partial, preview: true)!.tasks,
        isEmpty,
      );
      expect(
        RecordingSummaryText.tryParse(
          '$partial办任务，等周五再议。',
          preview: true,
        )!.tasks,
        contains('周五'),
      );
    },
  );

  test('allow natural topic lengths and one-line previews across genres', () {
    for (final (title, idea, extra) in [
      ('小舟归港', '一盏渔灯指明了归路。', '风浪中差点迷失方向。'),
      ('木匠访谈', '两位师傅在木料选择上有分歧。', '有人更看重纹理。'),
      ('光线与构图', '侧光让纹理更清晰。', '把灯放到侧面观察阴影。'),
      ('独处的想法', '想留出一段安静的时间。', ''),
      ('预约量尺', '周五下午到现场。', ''),
      ('关于老街历史建筑修缮工艺传承的访谈', '木窗保留原来的结构。', ''),
    ]) {
      final answer =
          '## 录音标题\n$title\n## 一句话结论\n$idea\n## 简短概览\n$title。'
          '${extra.isEmpty ? "" : "\n## 关键要点\n$extra"}';
      final summary = RecordingSummaryText.tryParse(answer)!;
      expect(summary.validTitle('date'), title);
      expect(summary.preview, idea);
      expect(summary.overview, isEmpty);
      expect(summary.keyPoints, extra);
      expect(summary.conclusions, isEmpty);
      expect(summary.tasks, isEmpty);
    }
  });

  test(
    'a narrative paragraph survives bilingual transport without meeting sections',
    () async {
      final previous = applicationLocale;
      addTearDown(() => setApplicationLocale(previous));
      for (final (language, opening, end, answer) in [
        (
          'zh',
          '雨天，船夫在河边打算收船。船舱还放着一个书包。',
          '他发现书包没拿走。船夫绕路把书包交还给孩子。',
          '## 录音标题\n船夫送还书包\n## 一句话结论\n'
              '船夫在收船前发现了孩子落下的书包。'
              '他冒着雨绕路送了回去。',
        ),
        (
          'en',
          'As the rain set in, the boatman was about to moor his boat. ',
          'He found a satchel in the cabin and took a detour to return it.',
          '## Recording title\nThe lost satchel\n## Key takeaway\n'
              'A boatman found a satchel in the cabin as he '
              'was about to moor. He took a detour through the rain to return it.',
        ),
      ]) {
        setApplicationLanguage(language);
        final source = AiSourceSnapshot(
          sessionId: 'story',
          title: 'Record',
          text: (opening * 40).substring(0, 503 - end.length) + end,
          textLayer: 'original',
          hasGaps: false,
        );
        final (_, response) = await _replay(source, answer);
        final parsed = RecordingSummaryText.tryParse(response)!;
        expect(parsed.headline, answer.split('\n').last);
        expect(
          parsed.preview,
          language == 'zh'
              ? '船夫在收船前发现了孩子落下的书包。'
              : 'A boatman found a satchel in the cabin as he was about to moor.',
        );
        expect(parsed.overview, isEmpty);
        expect(parsed.keyPoints, isEmpty);
        expect(parsed.conclusions, isEmpty);
        expect(parsed.tasks, isEmpty);
        expect(parsed.openQuestions, isEmpty);
      }
    },
  );

  test('home takes a whole narrative sentence without changing details', () {
    const header = '## 录音标题\n归程\n## 一句话结论\n';
    for (final (body, lead) in [
      ('返程车票每张 9.95 元。渡船已经停运。', '返程车票每张 9.95 元。'),
      (
        'The fare was 4.95 per person. They walked home.',
        'The fare was 4.95 per person.',
      ),
      (
        'The address is ferry.example.org. Fares vary.',
        'The address is ferry.example.org.',
      ),
      ('等到晚上才开船！他们连夜出发。', '等到晚上才开船！'),
    ]) {
      for (final streaming in [true, false]) {
        final parsed = RecordingSummaryText.tryParse(
          '$header$body',
          preview: streaming,
        )!;
        expect(parsed.preview, lead);
        expect(parsed.rawHeadline, body);
        expect(parsed.headline, body);
      }
    }

    for (final ambiguous in [
      '车票半价。但只限周五。',
      '门票十元。更正为每人八元。',
      '他说「今天出发。别误了船。」',
      'Dr. Li paid for both tickets.',
      'The boat runs daily. Except on holidays.',
      '车票 12.50 元，仅限周末使用',
    ]) {
      expect(
        RecordingSummaryText.tryParse('$header$ambiguous')!.preview,
        ambiguous,
      );
    }
    const legacy = '买了两张车票。还要订船票。';
    expect(
      RecordingSummaryText.tryParse('$header等船出发。\n## 简短概览\n$legacy')!.preview,
      legacy,
    );
    expect(RecordingSummaryText.tryParse('$header归程。经过江边。')!.preview, isEmpty);
  });

  test('missing or invalid usage is never converted to a zero count', () {
    final metrics = <Map<String, int>>[];
    SummaryInvocation.observer = (_, v) => metrics.add(v);
    addTearDown(() => SummaryInvocation.observer = null);
    final trace = SummaryInvocation.start('example');
    trace.usage(input: 0, output: -1, reasoning: '3');
    trace.finished();
    expect(metrics.last['inputTokens'], 0);
    expect(metrics.last.containsKey('outputTokens'), false);
    expect(metrics.last.containsKey('reasoningTokens'), false);
  });
}
