import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/asr/word_timing.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/timeline/transcription_gap.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/session_ai_source.dart';
import 'package:momentai/product/session_detail_controller.dart';
import 'package:momentai/product/widgets/ai_summary_result.dart';

import 'support/product/ai.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

const _rate = 16000;
const _price = '正式售价 179 元，首发优惠 159 元';
const _session = 'session_2';
final _record = sessionSummary(
  id: _session,
  title: '发布会',
  startedAt: DateTime(2026),
  durationMs: 577774,
);
final _config = AiConfiguration(
  baseUrl: 'https://example.invalid/v1',
  model: 'test',
);
TimelineItem _row(int from, int to, String words, {String id = _session}) =>
    TimelineItem.fromMap({
      'kind': 'transcript',
      'sessionId': id,
      'segmentId': 'bailian_${id}_${from * _rate}',
      'source': 'bailian',
      'isFinal': true,
      'sampleOffset': from * _rate,
      'endSample': to * _rate,
      'text': words,
    });

AiSourceSnapshot _source(
  List<TimelineItem> timeline, {
  SessionSummary? record,
}) => sessionAiSource(
  session: record ?? _record,
  timeline: timeline,
  refinement: const FullTextRefinementSnapshot.unavailable(),
);

AiPreparedRequest _chat(List<AiSourceSnapshot> sources) {
  final now = DateTime(2026);
  final conversation = AiConversation(
    id: 'one',
    title: 'test',
    createdAt: now,
    updatedAt: now,
    records: {for (final s in sources) s.sessionId: s.title},
  );
  return AiPreparedRequest.chat(
    configuration: _config,
    conversation: conversation,
    sources: sources,
    document: AiDocument(aiChatWorkspaceId, [], conversations: [conversation]),
    question: 'price?',
  );
}

void main() {
  final first = _row(105, 110, '正式售价 179 元，');
  final second = _row(111, 115, '首发优惠 159 元');
  final prices = _source([first, second]);
  const answer = '「$_price」';
  final tailRecord = SessionSummary.fromMap({
    'sessionId': _session,
    'state': 'completed',
    'durationSamples': 9036500,
    'hasTranscriptionGaps': true,
    'chunkCount': 565,
  });
  TimelineItem gap(int start, int end) => TimelineItem.fromMap({
    'type': cloudGapEventType,
    'sampleOffset': start,
    'payload': {'fromSample': start, 'toSample': end},
  });
  final tail = gap(9034868, 9036500);
  TimelineItem finalRow(
    int start,
    int end,
    String text, {
    String model = 'test',
  }) => TimelineItem.fromMap({
    'kind': 'transcript',
    'sessionId': _session,
    'segmentId': 'bailian_${_session}_$start',
    'source': 'bailian',
    'modelId': model,
    'isFinal': true,
    'sampleOffset': start,
    'endSample': end,
    'text': text,
  });

  for (final ms in [2180, 6550]) {
    test('verified $ms ms silence between prices and 102 ms tail', () {
      final a = finalRow(105 * _rate, 110 * _rate, first.text);
      final b = finalRow(110 * _rate + ms * 16, 119 * _rate, second.text);
      final source = _source([a, b, tail], record: tailRecord);
      expect(source.hasGaps, isTrue);
      expect(source.payload['hasConfirmedGaps'], isTrue);
      expect(source.payload.keys, isNot(contains('segments')));
      final c = AiPreparedRequest.summaryQuotes(source, answer).values.single;
      final saved = AiCitation.tryRead(c.toMap())!;
      expect(
        saved.resolvePassage(_session, source.withTitle('new').segments)?.parts,
        hasLength(2),
      );
      expect(
        _chat([source]).resolveCitations(answer).single.toMap(),
        c.toMap(),
      );
      const split = '「正式售价 179 元」和「首发优惠 159 元」';
      for (final links in [
        AiPreparedRequest.summaryQuotes(source, split).values,
        _chat([source]).resolveCitations(split),
      ]) {
        expect(links.map((v) => v.startSample), [
          a.sampleOffset,
          b.sampleOffset,
        ]);
      }
      for (final altered in [
        [a, gap(a.endSample, a.endSample + 1), b, tail],
        [a, gap(a.sampleOffset - 3, a.sampleOffset + 1), b, tail],
        [a, gap(b.endSample - 1, b.endSample + 1), b, tail],
        [a, b, gap(9034868, 9036501)],
        [a, b, gap(9034868, 9034868)],
        [a, b, gap(202, 200)],
        [
          a,
          b,
          TimelineItem.fromMap({
            'type': cloudGapEventType,
            'payload': {'fromSample': 0, 'toSample': 1},
          }),
        ],
        [
          a,
          b,
          TimelineItem.fromMap({'type': 'audio_interruption_began'}),
          tail,
        ],
        [
          finalRow(a.sampleOffset, a.endSample, a.text, model: 'unknown'),
          finalRow(b.sampleOffset, b.endSample, b.text, model: 'unknown'),
          tail,
        ],
        [
          a,
          b,
          TimelineItem.fromMap({'type': cloudGapEventType}),
        ],
        [a, b],
        [
          a,
          finalRow(b.sampleOffset, b.endSample, b.text, model: 'other'),
          tail,
        ],
        for (final event in [
          'user_pause_began',
          'audio_interruption_ended',
          'asr_queue_overflow',
        ])
          [
            a,
            TimelineItem.fromMap({'type': event, 'sampleOffset': a.endSample}),
            b,
            tail,
          ],
      ]) {
        final bad = _source(altered, record: tailRecord);
        expect(saved.matchesPassage(_session, bad.segments), isFalse);
        expect(AiPreparedRequest.summaryQuotes(bad, answer), isEmpty);
        expect(_chat([bad]).resolveCitations(answer), isEmpty);
      }
    });
  }

  test(
    'verified repair restores the local quote but never joins different recognizers',
    () {
      final start = first.endSample;
      final end = second.sampleOffset;
      final fill = TimelineItem.fromMap({
        'type': filledGapEventType,
        'sampleOffset': start,
        'payload': {
          'fromSample': start,
          'toSample': end,
          'modelId': 'local',
          'segments': [
            {'startSample': start, 'endSample': end, 'text': '本机补写'},
          ],
        },
      });
      final source = _source([first, gap(start, end), fill, second]);
      expect(source.hasGaps, isFalse);
      expect(
        AiPreparedRequest.summaryQuotes(
          source,
          '「本机补写」',
        ).values.single.startSample,
        start,
      );
      expect(
        AiPreparedRequest.summaryQuotes(source, '「本机补写首发优惠 159 元」'),
        isEmpty,
      );
      expect(_chat([source]).resolveCitations('「正式售价 179 元，本机补写」'), isEmpty);
      final pending = _source([first, gap(start, end), second]);
      expect(pending.hasGaps, isTrue);
      expect(
        AiPreparedRequest.summaryQuotes(pending, '「正式售价 179 元」「首发优惠 159 元」'),
        hasLength(2),
      );
      expect(AiPreparedRequest.summaryQuotes(pending, answer), isEmpty);
    },
  );

  test('an unfilled gap cannot split a single quoted sentence', () {
    final row = finalRow(105 * _rate, 119 * _rate, _price);
    final source = _source([
      row,
      gap(106 * _rate, 107 * _rate),
      tail,
    ], record: tailRecord);
    expect(AiPreparedRequest.summaryQuotes(source, answer), isEmpty);
    expect(_chat([source]).resolveCitations(answer), isEmpty);
  });

  for (final (start, word, lead, quote) in [
    (60280, 64900, '刚才说的是原定日期，', '新日期定在四月二十二日'),
    (322360, 330000, '再核对一下库存。', '线上分配一千八百件'),
  ]) {
    test('verified $word ms word survives late transcript gap', () {
      final row = finalRow(start * 16, (word + 4000) * 16, '$lead$quote。');
      final raw = _source([row, tail], record: tailRecord);
      final key = '「$quote」';
      final untimed = AiPreparedRequest.summaryQuotes(raw, key).values.single;
      expect(untimed.playbackSample, row.sampleOffset);
      LiveWordTiming.recent.remember(
        _session,
        row.sampleOffset,
        row.endSample,
        row.text,
        100 * 16,
        [
          {
            'text': lead.substring(0, lead.length - 1),
            'punctuation': lead[lead.length - 1],
            'begin_time': start - 100,
            'end_time': word - 300,
          },
          {'text': quote, 'begin_time': word - 100, 'end_time': word + 2500},
          {
            if (start == 60280) ...{
              'text': '',
              'punctuation': '。',
            } else
              'text': '。',
            'begin_time': word + 2500,
            'end_time': word + 2500,
          },
        ],
      );
      final current = _source([
        row,
        tail,
      ], record: tailRecord).withTitle('renamed');
      expect(current.payload['text'], raw.payload['text']);
      final timed = AiPreparedRequest.summaryQuotes(current, key).values.single;
      expect(timed.playbackSample, (word - 1500) * 16);
      expect(
        _chat([current]).resolveCitations(key).single.playbackSample,
        timed.playbackSample,
      );
      expect(timed.toMap(), {...untimed.toMap(), 'recordTitle': 'renamed'});
      expect(
        timed.resolvePassage(_session, raw.segments)?.sample,
        row.sampleOffset,
      );
      expect(
        _source([row], record: tailRecord).segments.single.wordStarts,
        isEmpty,
      );
      expect(
        _source([
          row,
          gap(9034868, 9036501),
        ], record: tailRecord).segments.single.wordStarts,
        isEmpty,
      );
    });
  }

  for (final timed in [false, true]) {
    testWidgets(
      'saved chat cues both halves in the selected renamed recording only (timed: $timed)',
      (tester) async {
        final now = DateTime(2026);
        final other = sessionSummary(
          id: 'other',
          title: _record.title,
          startedAt: now,
          durationMs: 577774,
        );
        final row = timed ? _row(99, 110, '初步数字作废。${first.text}') : first;
        final rows = [row, second, if (timed) tail];
        if (timed) {
          LiveWordTiming.recent.remember(
            _session,
            row.sampleOffset,
            row.endSample,
            row.text,
            row.sampleOffset,
            [
              {'text': '初步数字作废。', 'begin_time': 0, 'end_time': 3000},
              {'text': first.text, 'begin_time': 6000, 'end_time': 10500},
            ],
          );
        }
        final input = _source(rows);
        final task = _chat([
          if (!timed)
            _source([_row(2, 5, '另一场讨论', id: 'other')], record: other),
          input,
        ]);
        final run = AiRun(
          id: 'answer',
          kind: AiRunKind.chat,
          status: AiRunStatus.complete,
          question: '定价？',
          text: answer,
          sourceFingerprint: 'old',
          textLayer: 'live',
          hasGaps: false,
          model: 'test',
          endpoint: 'https://example.invalid/v1',
          createdAt: now,
          conversationId: 'saved',
          citations: task.resolveCitations(answer),
        );
        final saved = AiDocument(
          aiChatWorkspaceId,
          [run],
          conversations: [
            AiConversation(
              id: 'saved',
              title: '询价',
              createdAt: now,
              updatedAt: now,
              records: {if (!timed) other.sessionId: '原名', _session: '原名'},
            ),
          ],
        );
        final store = ShellAiDocument()
          ..last = AiDocument.fromMap(saved.toMap(), aiChatWorkspaceId);
        final history = store.last!.runs.single;
        expect(history.citations.single.word, isNull);
        if (timed) {
          final duplicate = AiSourceSnapshot(
            sessionId: 'other',
            title: '原名',
            text: _price,
            textLayer: 'live',
            hasGaps: false,
          );
          expect(
            AiSourceVersions([input, duplicate]).chatCues([history]),
            isEmpty,
          );
          expect(
            AiSourceVersions([input]).chatCues([
              history.withResult(
                text: history.text,
                status: history.status,
                citations: [],
              ),
            ]),
            isEmpty,
          );
        }
        final experience = FakeSessionExperienceGateway(
          playbackDurationMs: 577774,
          timeline: rows,
        );
        await tester.pumpWidget(
          productTestApp(
            FakeSessionRepository(initialItems: [other, _record]),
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
        Future<void> tap(String id) async {
          await tester.tap(find.byKey(ValueKey(id)));
          await tester.pumpAndSettle();
        }

        for (final key in ['tab-ai', 'ai-hub-history', 'ai-history-saved']) {
          await tap(key);
        }
        expect(find.textContaining(timed ? '01:43' : '01:45'), findsOneWidget);
        await tap('ai-citation-answer-0');
        expect(find.text(l10n.citedPassage), findsNWidgets(2));
        expect(experience.current.isPlaying, isFalse);
        await tap('product-playback-toggle');
        expect(
          experience.lastPlaybackSample,
          105 * _rate - (timed ? 24000 : 0),
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        experience.timelineItems[1] = _row(111, 115, '首发优惠 169 元');
        await tap('ai-citation-answer-0');
        expect(find.text(l10n.citationSourceChanged), findsOneWidget);
        expect(find.text(l10n.citedPassage), findsNothing);
      },
    );
  }

  testWidgets(
    'plain Markdown playback still requires current and saved evidence',
    (tester) async {
      const text = 'Meeting notes\n## Agenda\n$answer\n$answer\n「未写入的内容」';
      final saved = AiRun(
        id: 'fallback',
        kind: AiRunKind.summary,
        status: AiRunStatus.complete,
        question: '',
        text: text,
        sourceFingerprint: prices.fingerprint,
        summaryContentFingerprint: prices.summaryContentFingerprint,
        textLayer: prices.textLayer,
        hasGaps: false,
        model: 'test',
        endpoint: 'https://example.invalid/v1',
        createdAt: DateTime(2026),
        citations: AiPreparedRequest.summaryQuotes(
          prices,
          text,
        ).values.toList(),
      ).toMap();
      final hits = <int>[];
      Future<void> show({
        AiSourceSnapshot? source,
        bool changed = false,
        Map<String, Object?> patch = const {},
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildProductTheme(),
            locale: applicationLocale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: SingleChildScrollView(
                child: AiSummaryResult(
                  source: source ?? prices.withTitle('改名后的记录'),
                  sourceChanged: changed,
                  run: AiRun.fromMap({...saved, ...patch}),
                  onPlay: (c) async {
                    hits.add(c.playbackSample);
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final links = find.textContaining(l10n.summaryPlaySource);
      await show();
      expect(find.byKey(const Key('ai-run-fallback')), findsOneWidget);
      expect(find.textContaining('Agenda', findRichText: true), findsWidgets);
      expect(links, findsOneWidget);
      await tester.ensureVisible(links);
      await tester.tap(links);
      await tester.pumpAndSettle();
      expect(hits, [105 * _rate]);
      await show(changed: true);
      expect(links, findsNothing);
      await show(source: _source([first, _row(111, 115, '首发优惠 169 元')]));
      expect(links, findsNothing);
      for (final patch in [
        {'citations': <Object>[]},
        {'promptVersion': aiSummaryCitationVersion - 1},
        {'text': 'No matching quotes'},
        {'status': 'failed'},
        {'status': 'interrupted'},
        {'status': 'running'},
      ]) {
        await show(patch: patch);
        expect(links, findsNothing);
      }
      await show();
      expect(links, findsOneWidget);
    },
  );

  testWidgets('nine meeting references survive a rename and a cold reopen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.reset);
    final rows = [
      _row(67, 87, '上市日期改为下周五'),
      first,
      second,
      _row(130, 135, '首批生产 3000 件'),
      _row(150, 155, '线上 1800 件'),
      _row(167, 172, '线下 1000 件'),
      _row(175, 180, '备用 200 件'),
      _row(202, 209, '推广预算 6 万元'),
      _row(304, 311, '先做小批抽检'),
      _row(520, 546, '确认保修一年'),
    ];
    final quotes = [
      rows.first.text,
      _price,
      for (final t in rows.skip(3)) t.text,
    ];
    final summary =
        '## 录音标题\n新品发布评审\n## 一句话结论\n确认了定价和分配。\n## 关键要点\n${quotes.map((q) => '- 「$q」').join('\n')}';
    final source = _source(rows);
    final request = AiPreparedRequest.create(
      configuration: _config,
      source: source,
      kind: AiRunKind.summary,
      document: AiDocument(_session, []),
    );
    final expected = [
      67,
      105,
      130,
      150,
      167,
      175,
      202,
      304,
      520,
    ].map((s) => s * _rate);
    for (final task in [
      request,
      _chat([source]),
    ]) {
      expect(
        task.resolveCitations(summary).map((c) => c.playbackSample),
        expected,
      );
    }
    final run = AiRun(
      id: 'test',
      kind: AiRunKind.summary,
      status: AiRunStatus.complete,
      question: '',
      text: summary,
      sourceFingerprint: source.fingerprint,
      summaryContentFingerprint: source.summaryContentFingerprint,
      textLayer: source.textLayer,
      hasGaps: false,
      model: 'test',
      endpoint: 'https://example.invalid/v1',
      createdAt: DateTime(2026),
      citations: request.resolveCitations(summary),
    );
    final saved = AiRun.fromMap(run.toMap());
    final hits = <int>[];
    Future<void> show(AiSourceSnapshot current) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildProductTheme(),
          locale: applicationLocale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SingleChildScrollView(
              child: AiSummaryResult(
                source: current,
                sourceChanged: false,
                run: saved,
                onPlay: (c) async {
                  hits.add(c.playbackSample);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(_source(rows).withTitle('修改后的标题'));
    final links = find.textContaining(l10n.summaryPlaySource);
    expect(links, findsNWidgets(9));
    for (var i = 0; i < 9; i++) {
      await tester.ensureVisible(links.at(i));
      await tester.pumpAndSettle();
      await tester.tap(links.at(i));
      await tester.pumpAndSettle();
    }
    expect(hits, expected);
    await show(_source([...rows]..[2] = _row(111, 115, '首发优惠 169 元')));
    expect(links, findsNWidgets(8));
    expect(find.textContaining('01:45'), findsNothing);
  });

  test('a price crossing a line break has one exact link for either task', () {
    final request = AiPreparedRequest.create(
      configuration: _config,
      source: prices,
      kind: AiRunKind.summary,
      document: AiDocument(_session, []),
    );
    expect(prices.text, '正式售价 179 元，\n\n首发优惠 159 元');
    for (final task in [
      request,
      _chat([prices]),
    ]) {
      for (final separator in ['', ' ', '\r\n', '\n\n  ']) {
        final reply = answer.replaceFirst('，', '，$separator');
        final c = task.resolveCitations('$reply $answer').single;
        expect(c.startSample, 105 * _rate);
        expect(
          c.matchesPassage(_session, prices.withTitle('新名称').segments),
          isTrue,
        );
        expect(c.matchesPassage('other', prices.segments), isFalse);
        expect(
          c.matchesPassage(
            _session,
            _source([first, _row(111, 115, '首发优惠 169 元')]).segments,
          ),
          isFalse,
        );
        expect(
          c.matchesPassage(
            _session,
            _source([first, _row(111, 116, second.text)]).segments,
          ),
          isFalse,
        );
        final restored = AiCitation.tryRead(c.toMap())!;
        expect(restored.matchesPassage(_session, prices.segments), isTrue);
        expect(
          restored.matchesPassage(_session, [prices.segments.first]),
          isFalse,
        );
        expect(task.resolveCitations('「正式售价 1 79 元，首发优惠 159 元」'), isEmpty);
        expect(task.resolveCitations('「正式售价 179 元首发优惠 159 元」 01:45'), isEmpty);
        expect(task.resolveCitations('「正式售价 179 元，首发优惠 169 元」'), isEmpty);
      }
    }
  });

  test(
    'no ambiguous playback across a gap, overlap, interruption, or wrong recording',
    () {
      for (final rows in [
        [first, _row(114, 118, second.text)],
        [first, _row(109, 115, second.text)],
        [first, _row(111, 115, second.text, id: 'not-the-same')],
        [first, second, _row(124, 131, _price)],
        for (final barrier in [
          cloudGapEventType,
          'audio_interruption_began',
          'user_pause_began',
        ])
          [
            first,
            TimelineItem.fromMap({
              'type': barrier,
              'sampleOffset': 110 * _rate,
              'payload': {'fromSample': 110 * _rate, 'toSample': 111 * _rate},
            }),
            second,
          ],
      ]) {
        final source = _source(rows);
        expect(AiPreparedRequest.summaryQuotes(source, answer), isEmpty);
        expect(_chat([source]).resolveCitations(answer), isEmpty);
      }
      final withGap = _source(
        [first, second],
        record: sessionSummary(
          id: _session,
          title: 'gap',
          startedAt: DateTime(2026),
          durationMs: 577774,
          status: SessionStatus.completedWithGaps,
        ),
      );
      expect(AiPreparedRequest.summaryQuotes(withGap, answer), isEmpty);
      expect(
        AiPreparedRequest.summaryQuotes(
          withGap,
          '「首发优惠 159 元」',
        ).values.single.startSample,
        111 * _rate,
      );
      final copy = AiSourceSnapshot(
        sessionId: 'another',
        title: 'test',
        text: _price,
        textLayer: 'live',
        hasGaps: false,
      );
      expect(_chat([prices, copy]).resolveCitations(answer), isEmpty);
      expect(_chat([prices]).resolveCitations('「首发」'), hasLength(1));
      expect(AiPreparedRequest.summaryQuotes(prices, '「首发」'), isEmpty);
    },
  );

  test('speaker-only exact text still supports a unique chat citation', () {
    const text = '一段已核对的话';
    final source = AiSourceSnapshot(
      sessionId: 'record',
      title: 'test',
      text: '一段、已核对的话',
      textLayer: 'refined',
      hasGaps: false,
      segments: const [
        AiSourceSegment(segmentId: 'first', startSample: 100, text: text),
      ],
      speakerText: const {
        'segments': [
          {'text': text},
        ],
      },
    );
    expect(_chat([source]).resolveCitations('「$text」').single.startSample, 100);
    expect(AiPreparedRequest.summaryQuotes(source, '「$text」'), isEmpty);
  });

  for (final (start, word, lead, quote) in [
    (67, 78, '上周说的时间还要调整。', '上市日期改为下周五'),
    (520, 535, '刚才提到的是旧条款。', '确认保修一年'),
  ]) {
    test(
      'verified words at $word seconds seek with 1.5 s of lead-in',
      () async {
        final row = _row(start, word + 2, lead + quote);
        final before = _source([row]);
        final reply = '「$quote」';
        final fallback = AiPreparedRequest.summaryQuotes(
          before,
          reply,
        ).values.single;
        expect(fallback.playbackSample, start * _rate);
        final taskStart = (start - 2) * _rate;
        LiveWordTiming.recent.remember(
          _session,
          row.sampleOffset,
          row.endSample,
          row.text,
          taskStart,
          [
            {'text': lead, 'begin_time': 2000, 'end_time': 3000},
            {
              'text': quote,
              'begin_time': (word - start + 2) * 1000,
              'end_time': (word - start + 4) * 1000,
            },
          ],
        );
        final current = _source([row]);
        expect(current.payload, before.payload);
        expect(current.fingerprint, before.fingerprint);
        final precise = AiPreparedRequest.summaryQuotes(
          current,
          reply,
        ).values.single;
        expect(precise.matchesPassage(_session, current.segments), isTrue);
        expect(
          precise.resolvePassage(_session, before.segments)?.sample,
          start * _rate,
        );
        expect(precise.toMap(), fallback.toMap());
        expect(
          AiCitation.tryRead(precise.toMap())!.playbackSample,
          start * _rate,
        );
        expect(precise.playbackSample, word * _rate - 24000);
        expect(
          _chat([current]).resolveCitations(reply).single.playbackSample,
          precise.playbackSample,
        );
        final gateway = FakeSessionExperienceGateway(
          playbackDurationMs: 577774,
          timeline: [row],
        );
        final controller = SessionDetailController(
          session: _record,
          gateway: gateway,
        );
        addTearDown(controller.dispose);
        await controller.playFrom(row, citationSample: precise.playbackSample);
        expect(gateway.lastPlaybackSample, precise.playbackSample);
        expect(gateway.lastAnchorId, row.playbackId);
      },
    );
  }

  test(
    'no inferred timing for mismatched text, shifted sessions, or broken clocks',
    () {
      final cache = LiveWordTiming();
      const firstWord = {'text': 'first', 'begin_time': 0, 'end_time': 200};
      const lastWord = {'text': 'second', 'begin_time': 700, 'end_time': 1000};
      for (final words in [
        [lastWord, firstWord],
        [
          firstWord,
          {...lastWord, 'begin_time': 150},
        ],
        [
          firstWord,
          {...lastWord, 'end_time': 1001},
        ],
        [
          firstWord,
          {...lastWord, 'text': 'other'},
        ],
        [firstWord],
      ]) {
        cache.remember('a', 0, 16000, 'first second', 0, words);
        expect(cache.read('a', 0, 16000, 'first second'), isEmpty);
      }
      cache.remember('a', 0, 16000, 'first second', 0, [firstWord, lastWord]);
      expect(cache.read('a', 0, 16000, 'first second')[6], 11200);
      expect(cache.read('a', 0, 16000, 'first second')[8], isNull);
      cache.remember('a', 0, 16000, '新的上市日期', 0, [
        {...firstWord, 'text': '新的'},
        {...lastWord, 'text': '上市日期'},
      ]);
      expect(cache.read('a', 0, 16000, '新的上市日期')[4], 11200);
      expect(cache.read('b', 0, 16000, 'first second'), isEmpty);
      expect(cache.read('a', 0, 16000, 'first changed'), isEmpty);
      final local = RefinedWordTiming([
        for (final (i, value) in ['first', '▁second'].indexed)
          RefinedFullTextToken(
            text: value,
            atSample: i * 11200,
            sourceWindowIndex: 0,
            sourceTokenIndex: i,
          ),
      ]);
      expect(local.read(0, 16000, 'first second')[6], 11200);
      expect(local.read(0, 16000, 'first other'), isEmpty);
    },
  );
}
