import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_chat_presentation.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/widgets/ai_chat_turn.dart';
import 'package:momentai/product/widgets/ai_summary_result.dart';

AiRun _run(
  String id, {
  String? chat,
  AiRunStatus status = AiRunStatus.complete,
  String text = 'Answer',
}) => AiRun(
  id: id,
  kind: chat == null ? AiRunKind.summary : AiRunKind.chat,
  conversationId: chat,
  status: status,
  question: 'Question $id',
  text: text,
  model: 'Model $id',
  error: status == AiRunStatus.failed ? 'Offline' : null,
  totalTokens: 17,
  endpoint: 'https://example.test/v1',
  sourceFingerprint: id,
  textLayer: 'transcript',
  hasGaps: false,
  createdAt: DateTime.utc(2026, 1, 12),
);

Widget _app(Widget result) => MaterialApp(
  locale: applicationLocale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  theme: buildProductTheme(brightness: Brightness.dark),
  home: Scaffold(body: SingleChildScrollView(child: result)),
);

void main() {
  test(
    'local conversation keeps older, failed and mixed-model turns in order',
    () {
      final document = AiDocument('record', [
        for (var i = 0; i < 7; i++) _run('$i', chat: 'a'),
        _run('summary'),
        _run('other', chat: 'b'),
        _run('failed', chat: 'a', status: AiRunStatus.failed),
      ]);
      expect(document.chatTurnsFor('a').map((r) => r.id), [
        for (var i = 0; i < 7; i++) '$i',
        'failed',
      ]);
      expect(document.chatTurnsFor('b').single.id, 'other');
      expect(document.chatTurnsFor('unknown'), isEmpty);
    },
  );

  testWidgets(
    'a failed chat turn keeps its partial answer and only offers an available retry',
    (tester) async {
      final run = _run('a', chat: 'chat', status: AiRunStatus.failed);
      var retries = 0;
      Future<void> show(VoidCallback? retry) => tester.pumpWidget(
        _app(
          AiChatTurn(
            run: run,
            onRetry: retry,
            sources: const Text('Reference'),
          ),
        ),
      );
      await show(null);
      expect(find.text('Reference'), findsOneWidget);
      expect(find.text('Offline'), findsOneWidget);
      expect(find.text(l10n.sendAgain), findsNothing);
      await show(() => retries++);
      await tester.tap(find.text(l10n.sendAgain));
      expect(retries, 1);
    },
  );

  testWidgets(
    'summary status controls the footer and the source notice follows the interface language',
    (tester) async {
      final locale = applicationLocale;
      addTearDown(() => setApplicationLocale(locale));
      setApplicationLanguage('zh');
      final source = _run(
        's',
        text:
            '## ${l10n.keyTakeaway}\nHeadline\n'
            '## ${l10n.overview}\nOverview\n'
            '## ${l10n.keyPoints419}\n- Topic\n'
            '## ${l10n.conclusions420}\n- Result',
      );
      Future<void> show(AiRun run) async {
        await tester.pumpWidget(
          _app(AiSummaryResult(run: run, sourceChanged: true)),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(l10n.theRecordingTextOrSpeakersHaveChanged),
          findsOneWidget,
        );
      }

      await show(source);
      expect(find.byKey(const Key('ai-summary-structured')), findsOneWidget);
      expect(find.text('17 tokens'), findsNothing);
      setApplicationLanguage('en');
      await show(source);
      expect(find.byKey(const Key('ai-summary-structured')), findsOneWidget);
      await show(
        source.withResult(
          status: AiRunStatus.interrupted,
          text: source.text,
          totalTokens: 17,
        ),
      );
      expect(find.byKey(const Key('ai-summary-structured')), findsNothing);
      expect(find.text('17 tokens'), findsOneWidget);
      expect(
        find.text('${source.model} · ${l10n.interrupted428}'),
        findsOneWidget,
      );
    },
  );
}
