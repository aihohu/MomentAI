import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';

import 'support/product/ai.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

class _StreamProvider implements AiProvider {
  late StreamController<AiStreamEvent> events;

  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation,
  ) {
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

Future<void> _open(
  WidgetTester tester,
  _StreamProvider provider,
  ShellAiDocument store,
) async {
  tester.view.physicalSize = const Size(402, 874);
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
  await tester.pumpWidget(
    productTestApp(
      FakeSessionRepository(),
      FakeCaptureGateway(),
      experience: FakeSessionExperienceGateway(timeline: interviewTimeline()),
      aiServices: AiServices(
        credentials: ShellCredentials(catalog),
        provider: provider,
        documentStore: (_) => store,
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _tap(tester, find.byKey(const Key('product-session-session_2')));
  await _tap(tester, find.byKey(const Key('detail-ai-summary-tab')));
  await _generate(tester);
}

void main() {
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
      // Save a nonzero offset before Markdown changes to structured text.
      controller.jumpTo(400);
      await tester.pump();
      provider.events.add(const AiStreamEvent(finished: true));
      await provider.events.close();
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(400, 1));
      expect(store.last!.runs.single.text, text);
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
      expect(store.last!.runs.first.text, text);
      expect(store.last!.runs.last.status, AiRunStatus.interrupted);
    },
    variant: _platforms,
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
