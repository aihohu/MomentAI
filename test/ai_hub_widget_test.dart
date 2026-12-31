import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_ports.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/pages/ai_hub_page.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/session_ai_source.dart';

import 'support/acceptance_render.dart';

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.pump();
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

String _input(WidgetTester tester) =>
    tester.widget<TextField>(_key('ai-hub-input')).controller!.text;

void main() {
  _Harness fullHistory() {
    final h = _Harness();
    final now = DateTime(2026, 12, 1);
    h.doc.saved = AiDocument(
      aiChatWorkspaceId,
      const [],
      conversations: [
        for (var i = 0; i < aiMaximumConversations; i++)
          AiConversation(
            id: 'old-$i',
            title: '旧访谈 $i',
            draft: '待发 $i',
            createdAt: now,
            updatedAt: now.add(Duration(minutes: i)),
          ),
      ],
    );
    return h;
  }

  const draftAtLimit = '到达上限的访谈草稿';
  for (final swipe in [false, true]) {
    testWidgets(
      'chat at capacity: ${swipe ? "edge swipe" : "button"} allows deleting old chats and keeps the draft',
      (tester) async {
        final h = fullHistory();
        await tester.pumpWidget(h.app());
        await tester.pumpAndSettle();
        await tester.enterText(_key('ai-hub-input'), draftAtLimit);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(find.text(l10n.aiHubDraftLimit), findsOneWidget);
        if (swipe) {
          await tester.dragFrom(const Offset(2, 320), const Offset(330, 0));
          await tester.pumpAndSettle();
        } else {
          await _tap(tester, 'ai-hub-history');
        }
        final id = h.doc.saved!.conversations.last.id;
        await tester.tap(
          find.descendant(
            of: _key('ai-history-$id'),
            matching: find.byType(PopupMenuButton<String>),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.deleteConversation));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.delete353));
        await tester.pumpAndSettle();
        final chats = h.doc.saved!.conversations;
        expect(chats, hasLength(aiMaximumConversations));
        expect(chats.any((c) => c.id == id), isFalse);
        expect(chats.last.draft, draftAtLimit);
        expect(_input(tester), draftAtLimit);
        expect(h.provider.calls, isEmpty);
      },
    );
  }
  testWidgets(
    'full history: detail back allows staying or copying the unsaved draft before leaving',
    (tester) async {
      final h = fullHistory();
      var returned = false;
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        h.app(initial: [h.records.first], onReturn: () => returned = true),
      );
      await tester.pumpAndSettle();
      await tester.enterText(_key('ai-hub-input'), draftAtLimit);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.stay));
      await tester.pumpAndSettle();
      expect(returned, isFalse);
      expect(copied, isNull);
      expect(_input(tester), draftAtLimit);
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      await tester.pumpAndSettle();
      await _tap(tester, 'ai-copy-draft-and-leave');
      expect(copied, draftAtLimit);
      expect(returned, isTrue);
      expect(h.doc.saved!.conversations, hasLength(aiMaximumConversations));
      expect(h.provider.calls, isEmpty);
    },
  );
  testWidgets(
    'multi-selection count is always visible and opens the checked records on narrow screens',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final h = _Harness();
      final records = [
        for (int i = 0; i < 5; i++)
          SessionSummary.fromMap({
            'sessionId': 'id-$i',
            'title': '同名的超长中文录音访谈标题和相关资料',
            'state': 'completed',
            'transcriptCount': 1,
          }),
      ];
      await tester.pumpWidget(h.app(initial: records, inventory: records));
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pumpAndSettle();
      expect(find.text(l10n.aiHubLinkedCount(5)).hitTestable(), findsOneWidget);
      tester.view.resetViewInsets();
      await _tap(tester, 'ai-hub-linked-count');
      expect(find.textContaining(l10n.homeLocalRecording), findsWidgets);
      expect(
        tester.widget<CheckboxListTile>(_key('ai-scope-id-0')).value,
        isTrue,
      );
      await _tap(tester, 'ai-scope-id-0');
      await _tap(tester, 'ai-scope-apply');
      expect(find.text(l10n.aiHubLinkedCount(4)), findsOneWidget);
      expect(h.provider.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  final acceptance = Platform.environment['MOMENT_STALE_ACCEPTANCE_OUTPUT'];
  final controlsOutput = Platform.environment['MOMENT_CONTROLS_OUTPUT'];
  if (acceptance != null || controlsOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }
  testWidgets(
    'tapping chat whitespace dismisses the keyboard and keeps the draft',
    (tester) async {
      final h = _Harness();
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      final input = _key('ai-hub-input');
      await tester.enterText(input, '未发送的草稿');
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.tapAt(const Offset(12, 135));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(_input(tester), '未发送的草稿');
      expect(h.provider.calls, isEmpty);
    },
  );

  testWidgets(
    'holding empty chat input produces a draft only, while text keeps native selection',
    (tester) async {
      const channel = MethodChannel('org.hohu.momentai/chat_dictation');
      final calls = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'available' => true,
          'finish' => '语音草稿',
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final h = _Harness();
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      final input = _key('ai-hub-input');
      await tester.tapAt(tester.getCenter(input));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      final press = await tester.startGesture(tester.getCenter(input));
      await tester.pump(const Duration(milliseconds: 650));
      expect(calls.last.method, 'start');
      expect(_input(tester), isEmpty);
      await press.up();
      await tester.pumpAndSettle();
      expect(calls.map((c) => c.method), ['available', 'start', 'finish']);
      expect(calls[1].arguments['id'], calls[2].arguments['id']);
      expect(_input(tester), '语音草稿');
      await tester.longPress(input);
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'start'), hasLength(1));
      expect(h.provider.calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 500));
    },
  );

  testWidgets(
    'silent dictation and slide-to-cancel return to an empty composer',
    (tester) async {
      const channel = MethodChannel('org.hohu.momentai/chat_dictation');
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      var finishes = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'available') return true;
        if (call.method == 'finish') {
          if (++finishes == 1) throw PlatformException(code: 'empty');
          if (finishes == 2) return '  ';
          return '保留这句';
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final h = _Harness();
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      final input = _key('ai-hub-input');
      final strings = tester.element(input).strings;
      Future<TestGesture> hold() async {
        final press = await tester.startGesture(tester.getCenter(input));
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text(strings.chatVoiceRelease), findsOneWidget);
        return press;
      }

      for (var i = 0; i < 2; i++) {
        await (await hold()).up();
        await tester.pumpAndSettle();
        expect(_input(tester), isEmpty);
        expect(find.text(strings.chatVoiceHint), findsOneWidget);
        expect(find.textContaining('听清'), findsNothing);
        expect(find.text(strings.chatVoiceFailed), findsNothing);
      }
      final cancel = await hold();
      await cancel.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(find.text(strings.chatVoiceCancel), findsOneWidget);
      await cancel.up();
      await tester.pumpAndSettle();
      expect(calls.last, 'cancel');
      expect(_input(tester), isEmpty);
      final retry = await hold();
      await retry.moveBy(const Offset(0, -60));
      await retry.moveBy(const Offset(0, 60));
      await retry.up();
      await tester.pumpAndSettle();
      expect(calls.last, 'finish');
      expect(_input(tester), '保留这句');
      expect(h.provider.calls, isEmpty);
    },
  );

  testWidgets('leaving while holding cancels the microphone without sending', (
    tester,
  ) async {
    const channel = MethodChannel('org.hohu.momentai/chat_dictation');
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      c,
    ) async {
      calls.add(c.method);
      return c.method == 'available' ? true : null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final h = _Harness();
    await tester.pumpWidget(h.app());
    await tester.pumpAndSettle();
    final press = await tester.startGesture(
      tester.getCenter(_key('ai-hub-input')),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpWidget(const SizedBox());
    await press.up();
    await tester.pumpAndSettle();
    expect(calls, ['available', 'start', 'cancel']);
    expect(h.provider.calls, isEmpty);
  });

  for (final outcome in ['permission_ready', 'permission']) {
    testWidgets(
      'first dictation permission after release reports $outcome without recording',
      (tester) async {
        const channel = MethodChannel('org.hohu.momentai/chat_dictation');
        final approval = Completer<void>();
        final calls = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'available') return true;
          if (call.method == 'start') {
            await approval.future;
            throw PlatformException(code: outcome);
          }
          fail('Unexpected native call: ${call.method}');
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final h = _Harness();
        await tester.pumpWidget(h.app());
        await tester.pumpAndSettle();
        final press = await tester.startGesture(
          tester.getCenter(_key('ai-hub-input')),
        );
        await tester.pump(const Duration(milliseconds: 650));
        await press.up();
        await tester.pump();
        expect(calls, ['available', 'start']);
        approval.complete();
        await tester.pumpAndSettle();
        final strings = tester.element(_key('ai-hub-input')).strings;
        expect(
          find.text(
            outcome == 'permission_ready'
                ? strings.chatVoiceReady
                : strings.chatVoicePermission,
          ),
          findsOneWidget,
        );
        expect(calls, ['available', 'start']);
        expect(_input(tester), isEmpty);
        expect(h.provider.calls, isEmpty);
      },
    );
  }

  testWidgets('iPhone 17 Pro chat toolbar and rename with keyboard', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    tester.view.padding = const FakeViewPadding(top: 62, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 62, bottom: 34);
    addTearDown(tester.view.reset);
    final h = _Harness();
    final theme = buildProductTheme().copyWith(platform: TargetPlatform.iOS);
    await tester.pumpWidget(
      RepaintBoundary(
        key: acceptanceRenderBoundary,
        child: h.app(
          theme: controlsOutput == null ? theme : acceptanceTheme(theme),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: _key('ai-hub-new'),
        matching: find.byIcon(Icons.note_add_outlined),
      ),
      findsOneWidget,
    );
    if (controlsOutput != null) {
      await saveAcceptanceFrame(tester, controlsOutput, 402, 'ai-toolbar');
    }
    await tester.enterText(_key('ai-hub-input'), '讨论访谈提纲');
    await _tap(tester, 'ai-hub-history');
    final item = _key('ai-history-${h.doc.saved!.conversations.single.id}');
    await tester.tap(
      find.descendant(of: item, matching: find.byType(PopupMenuButton<String>)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.renameConversation));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final field = find.descendant(of: dialog, matching: find.byType(TextField));
    final save = find.descendant(
      of: dialog,
      matching: find.byType(FilledButton),
    );
    await tester.enterText(field, '   ');
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    tester.view.viewInsets = const FakeViewPadding(bottom: 291);
    await tester.enterText(field, '访谈提纲');
    await tester.pumpAndSettle();
    expect(save.hitTestable(), findsOneWidget);
    if (controlsOutput != null) {
      await saveAcceptanceFrame(tester, controlsOutput, 402, 'rename');
    }
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(h.doc.saved!.conversations.single.title, '访谈提纲');
  });
  for (final width in [390, 320]) {
    testWidgets('$width linked answers reflect only known source changes', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(
        width.toDouble(),
        width == 390 ? 844 : 640,
      );
      tester.platformDispatcher.textScaleFactorTestValue = width == 390
          ? 1
          : 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final h = _Harness();
      const original = '请把白板上的建议整理成一页。';
      var transcript = original;
      var unavailable = false;
      final records = [
        for (final entry in {'a': '跟进会议', 'b': '周五产品访谈', 'c': '无关记录'}.entries)
          SessionSummary.fromMap({
            'sessionId': entry.key,
            'title': entry.value,
            'state': 'completed',
          }),
      ];
      AiSourceSnapshot source(String id) => AiSourceSnapshot(
        sessionId: id,
        title: records.singleWhere((r) => r.sessionId == id).title,
        text: id == 'b' ? transcript : '周五上午发出纪要。',
        textLayer: l10n.originalTranscript,
        hasGaps: false,
      );
      Widget app(List<SessionSummary> inventory) => RepaintBoundary(
        key: acceptanceRenderBoundary,
        child: h.app(
          inventory: inventory,
          source: (id) async {
            if (unavailable) throw const AiFailure('无法读取');
            return source(id);
          },
          theme: acceptance == null
              ? buildProductTheme()
              : acceptanceTheme(buildProductTheme()),
          onOpenRecord: (record, {citation}) async {
            expect(record.sessionId, 'b');
            transcript = '请把白板上的建议整理成两页。';
          },
        ),
      );
      // The send order is deliberately different from the library order.
      final date = DateTime.utc(2026, 12, 1);
      final chat = AiConversation(
        id: 'friday',
        title: '访谈复盘',
        createdAt: date,
        updatedAt: date,
        draft: '回听后继续',
        records: {'b': records[1].title, 'a': records[0].title},
      );
      final sentVersion = aiSourceSetFingerprint([
        source('b').fingerprint,
        source('a').fingerprint,
      ]);
      final run = AiRun(
        id: 'first',
        kind: AiRunKind.chat,
        status: AiRunStatus.complete,
        question: '白板上的建议要如何整理？',
        text: original,
        sourceFingerprint: sentVersion,
        textLayer: l10n.originalTranscript,
        hasGaps: false,
        model: 'one',
        endpoint: '',
        createdAt: date,
        conversationId: chat.id,
        promptVersion: 4,
      );
      h.doc.saved = AiDocument(aiChatWorkspaceId, [run], conversations: [chat]);
      final stale = find.text(l10n.theRecordingTextOrSpeakersHaveChanged423);
      await tester.pumpWidget(app(records));
      await tester.pumpAndSettle();
      await _tap(tester, 'ai-hub-history');
      await _tap(tester, 'ai-history-friday');
      expect(h.sources, ['b', 'a']);
      expect(stale, findsNothing);
      final link = _key('ai-record-first-0');
      await tester.ensureVisible(link);
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(stale, findsOneWidget);
      expect(_input(tester), '回听后继续');
      expect(h.doc.saved!.runs.single.sourceFingerprint, sentVersion);
      expect(h.doc.saved!.conversations.single.recordIds, ['b', 'a']);
      expect(find.text(original), findsOneWidget);
      if (acceptance != null) {
        await tester.ensureVisible(stale);
        await tester.pumpAndSettle();
        await saveAcceptanceFrame(tester, acceptance, width, 'answer-updated');
      }
      // A temporarily unreadable or deleted source proves nothing about revisions.
      unavailable = true;
      await tester.pumpWidget(app([...records]));
      await tester.pumpAndSettle();
      expect(stale, findsNothing);
      final beforeDelete = h.sources.length;
      await tester.pumpWidget(
        app(records.where((r) => r.sessionId != 'b').toList()),
      );
      await tester.pumpAndSettle();
      expect(h.sources.length, beforeDelete);
      expect(find.text(l10n.aiHubMissing), findsOneWidget);
      expect(stale, findsNothing);
      expect(h.sources, isNot(contains('c')));
      expect(h.provider.calls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'a fresh answer uses current text and switching chats drops a pending check',
    (tester) async {
      final h = _Harness();
      var text = '旧访谈';
      Completer<void>? wait;
      final app = h.app(
        initial: h.records.take(2).toList(),
        source: (id) async {
          if (wait != null) await wait.future;
          return AiSourceSnapshot(
            sessionId: id,
            title: '访谈 $id',
            text: text,
            textLayer: l10n.originalTranscript,
            hasGaps: false,
          );
        },
      );
      await tester.pumpWidget(app);
      await tester.pumpAndSettle();
      Future<void> send(String question) async {
        await tester.enterText(_key('ai-hub-input'), question);
        await _tap(tester, 'ai-hub-send');
        expect(_key('ai-hub-confirm'), findsNothing);
      }

      await send('第一个问题');
      text = '新访谈';
      await send('第二个问题');
      expect(h.provider.calls, hasLength(1));
      expect(_input(tester), '第二个问题');
      expect(find.text(l10n.aiHubTranscriptUpdated), findsOneWidget);
      await _tap(tester, 'ai-hub-send');
      final runs = h.doc.saved!.runs;
      final stale = find.text(l10n.theRecordingTextOrSpeakersHaveChanged423);
      expect(runs, hasLength(2));
      expect(
        find.descendant(of: _key(runs.first.id), matching: stale),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _key(runs.last.id), matching: stale),
        findsNothing,
      );
      final chat = h.doc.saved!.conversations.single.id;
      await _tap(tester, 'ai-hub-new');
      wait = Completer<void>();
      h.sources.clear();
      await _tap(tester, 'ai-hub-history');
      await _tap(tester, 'ai-history-$chat');
      expect(h.sources, ['a']);
      await _tap(tester, 'ai-hub-new');
      wait.complete();
      await tester.pumpAndSettle();
      expect(h.sources, ['a']);
      expect(stale, findsNothing);
      expect(find.text(l10n.aiHubGreeting), findsOneWidget);
      expect(h.provider.calls, hasLength(2));
    },
  );
  test(
    'switching interface language keeps existing linked answer versions',
    () {
      final en = lookupAppLocalizations(const Locale('en'));
      AiSourceSnapshot sample(
        String title,
        String layer,
        String text, {
        bool fallback = true,
      }) => AiSourceSnapshot(
        sessionId: 'a',
        title: title,
        usesFallbackTitle: fallback,
        textLayer: layer,
        text: text,
        hasGaps: false,
      );
      final previous = sample(en.untitledRecording, en.refinedText, '同一份访谈');
      final current = sample(l10n.untitledRecording, l10n.refinedText, '同一份访谈');
      final legacy = previous.fingerprintWithLabels(
        title: previous.title,
        textLayer: previous.textLayer,
      );
      expect(current.fingerprint, previous.fingerprint);
      expect(current.fingerprint, isNot(legacy));
      expect(displayVersionsForAiSources([current]), contains(legacy));
      final changed = sample(l10n.untitledRecording, l10n.refinedText, '访谈已更新');
      expect(displayVersionsForAiSources([changed]), isNot(contains(legacy)));
      final literal = sample(
        en.untitledRecording,
        l10n.refinedText,
        '同一份访谈',
        fallback: false,
      );
      expect(literal.fingerprint, isNot(current.fingerprint));
      expect(displayVersionsForAiSources([literal]), isNot(contains(legacy)));
    },
  );
  testWidgets('older answers keep record links without invented times', (
    tester,
  ) async {
    final h = _Harness();
    final date = DateTime.utc(2026, 12, 1);
    final chat = AiConversation(
      id: 'saved-chat',
      title: '访谈复盘',
      createdAt: date,
      updatedAt: date,
      records: {'a': '访谈 a', 'removed': '旧访谈'},
    );
    h.doc.saved = AiDocument(
      aiChatWorkspaceId,
      [
        for (final version in [4, aiCitationPromptVersion])
          AiRun(
            id: 'run-$version',
            kind: AiRunKind.chat,
            status: AiRunStatus.complete,
            question: '访谈说了什么？',
            text: '回听后再确认。',
            promptVersion: version,
            sourceFingerprint: 'fixture',
            textLayer: '原文',
            hasGaps: false,
            model: 'one',
            endpoint: '',
            createdAt: date,
            conversationId: chat.id,
          ),
      ],
      conversations: [chat],
    );
    final opened = <String>[];
    await tester.pumpWidget(
      h.app(
        onOpenRecord: (record, {citation}) async {
          expect(citation, isNull);
          opened.add(record.sessionId);
        },
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, 'ai-hub-history');
    await _tap(tester, 'ai-history-${chat.id}');
    final oldLink = _key('ai-record-run-4-0');
    await tester.ensureVisible(oldLink);
    await tester.tap(oldLink);
    await tester.pumpAndSettle();
    expect(opened, ['a']);
    final removed = _key('ai-record-run-4-1');
    final unavailable = tester.widget<TextButton>(
      find.descendant(of: removed, matching: find.byType(TextButton)),
    );
    expect(unavailable.onPressed, isNull);
    expect(
      find.textContaining('旧访谈 · ${l10n.citationRecordingMissing}'),
      findsOneWidget,
    );
    expect(_key('ai-record-run-$aiCitationPromptVersion-0'), findsNothing);
    expect(_key('ai-citation-run-$aiCitationPromptVersion-0'), findsNothing);
    expect(h.sources, isEmpty);
    expect(h.provider.calls, isEmpty);
  });

  testWidgets('ordinary chat sends once without a sheet, streams and stops', (
    tester,
  ) async {
    final h = _Harness()..withSpeakers.add('a');
    final stream = StreamController<AiStreamEvent>();
    h.provider.response = () => stream.stream;
    await tester.pumpWidget(h.app());
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.enterText(_key('ai-hub-input'), '你好\n第二行');
    await _tap(tester, 'ai-hub-send');
    expect(_key('ai-hub-confirm'), findsNothing);
    expect(_input(tester), isEmpty);
    expect(h.sources, isEmpty);
    expect(h.provider.calls.single.last.content, contains('第二行'));
    stream.add(const AiStreamEvent(text: '流式片段'));
    await tester.pumpAndSettle();
    expect(find.byTooltip(l10n.stopGenerating), findsOneWidget);
    expect(h.doc.saved!.runs.single.text, isEmpty);
    await _tap(tester, 'ai-hub-send');
    await stream.close();
    await tester.pumpAndSettle();
    expect(h.doc.saved!.runs.single.status, AiRunStatus.interrupted);
    expect(h.doc.saved!.runs.single.text, '流式片段');
    expect(_input(tester), '你好\n第二行');
    expect(h.doc.saved!.conversations.single.draft, '你好\n第二行');
  });

  testWidgets(
    'ordinary chat carries only its own turns between cloud and local models',
    (tester) async {
      final h = _Harness(includeLocalModel: true);
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      await tester.enterText(_key('ai-hub-input'), 'First question');
      await _tap(tester, 'ai-hub-send');
      final id = h.doc.saved!.conversations.single.id;

      Future<void> switchWithDraft(String choice, String question) async {
        final count = h.provider.calls.length;
        await tester.enterText(_key('ai-hub-input'), question);
        await _tap(tester, 'ai-hub-model');
        await tester.tap(
          find.widgetWithText(CheckedPopupMenuItem<Object>, choice),
        );
        await tester.pumpAndSettle();
        expect(h.provider.calls, hasLength(count));
        expect(_input(tester), question);
        expect(h.doc.saved!.conversations.single.id, id);
        await _tap(tester, 'ai-hub-send');
        expect(h.provider.calls, hasLength(count + 1));
      }

      await switchWithDraft('Ollama · 本机模型', 'Local follow-up');
      expect(h.provider.calls.last.map((m) => m.content), [
        'First question',
        '收到',
        'Local follow-up',
      ]);
      await switchWithDraft(l10n.aiHubFollowDefault, 'Cloud follow-up');
      expect(h.provider.calls.last.map((m) => m.content), [
        'First question',
        '收到',
        'Local follow-up',
        '收到',
        'Cloud follow-up',
      ]);
      expect(h.doc.saved!.runs.map((r) => r.modelProfileId), [
        'one',
        'offline',
        'one',
      ]);
      expect(h.doc.saved!.conversations.single.id, id);
      await _tap(tester, 'ai-hub-new');
      await tester.enterText(_key('ai-hub-input'), 'New topic');
      await _tap(tester, 'ai-hub-send');
      expect(h.provider.calls.last.single.content, 'New topic');
      expect(h.sources, isEmpty);
    },
  );

  testWidgets('only a scope change forks chat and keeps the draft', (
    tester,
  ) async {
    final h = _Harness()..withSpeakers.add('a');
    await tester.pumpWidget(h.app());
    await tester.pumpAndSettle();
    await tester.enterText(_key('ai-hub-input'), '普通草稿');
    await _tap(tester, 'ai-hub-new');
    await _tap(tester, 'ai-hub-attach');
    await _tap(tester, 'ai-scope-a');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(l10n.aiHubGreeting), findsOneWidget);
    await _tap(tester, 'ai-hub-attach');
    await _tap(tester, 'ai-scope-a');
    await _tap(tester, 'ai-scope-b');
    await _tap(tester, 'ai-scope-apply');
    expect(h.sources.toSet(), {'a', 'b'});
    h.sources.clear();
    await tester.enterText(_key('ai-hub-input'), '比较记录');
    await _tap(tester, 'ai-hub-send');
    expect(_key('ai-hub-confirm'), findsNothing);
    expect(h.sources, ['a', 'b']);
    final payload = h.provider.calls.single.map((m) => m.content).join();
    expect(payload, contains('文字 a'));
    expect(payload, contains('文字 b'));
    expect(payload, contains('访谈主持人'));
    expect(payload, isNot(contains('文字 c')));
    final sent = h.doc.saved!.conversations.singleWhere(
      (c) => c.records.isNotEmpty,
    );
    await tester.enterText(_key('ai-hub-input'), '下一个问题');
    await _tap(tester, 'ai-hub-model');
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<Object>, '测试服务 · 模型二'),
    );
    await tester.pumpAndSettle();
    expect(_input(tester), '下一个问题');
    expect(find.text('比较记录'), findsOneWidget);
    expect(h.provider.calls, hasLength(1));
    expect(h.doc.saved!.conversations, hasLength(2));
    expect(h.doc.saved!.conversations.last.id, sent.id);
    expect(h.doc.saved!.conversations.last.recordIds, ['a', 'b']);
    expect(h.doc.saved!.conversations.last.modelProfileId, 'two');
    await _tap(tester, 'ai-hub-send');
    expect(h.provider.calls, hasLength(2));
    final followUp = h.provider.calls.last;
    expect(followUp[1].content, contains('文字 a'));
    expect(followUp[2].content, contains('文字 b'));
    expect(followUp.skip(3).map((m) => m.content), ['比较记录', '收到', '下一个问题']);
    expect(h.doc.saved!.runs.map((r) => r.modelProfileId), ['one', 'two']);
    expect(
      h.doc.saved!.runs.map((r) => r.conversationId),
      everyElement(sent.id),
    );
    await tester.enterText(_key('ai-hub-input'), 'Only the second recording');
    await _tap(tester, 'ai-hub-attach');
    await _tap(tester, 'ai-scope-a');
    await _tap(tester, 'ai-scope-apply');
    expect(h.doc.saved!.conversations.last.recordIds, ['b']);
    expect(h.doc.saved!.conversations.last.id, isNot(sent.id));
    expect(_input(tester), 'Only the second recording');
    await _tap(tester, 'ai-hub-send');
    expect(h.provider.calls.last, hasLength(3));
    expect(h.provider.calls.last[1].content, contains('文字 b'));
    expect(h.provider.calls.last.last.content, 'Only the second recording');
    await _tap(tester, 'ai-hub-history');
    final ordinary = h.doc.saved!.conversations.singleWhere(
      (c) => c.records.isEmpty,
    );
    await _tap(tester, 'ai-history-${ordinary.id}');
    expect(_input(tester), '普通草稿');
    await _tap(tester, 'ai-hub-history');
    await _tap(tester, 'ai-history-${sent.id}');
    expect(find.byType(SelectableText), findsWidgets);
    expect(find.text('比较记录'), findsOneWidget);
    await _tap(tester, 'ai-hub-history');
    final panel = find.byType(Drawer);
    final initialLeft = tester.getTopLeft(panel).dx;
    final drag = await tester.startGesture(const Offset(290, 250));
    await drag.moveBy(const Offset(-60, 0));
    await tester.pump();
    await drag.moveBy(const Offset(-60, 0));
    await tester.pump();
    expect(tester.getTopLeft(panel).dx, lessThan(initialLeft - 40));
    await drag.moveBy(const Offset(-150, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failure retries the failed question while keeping an unrelated draft',
    (tester) async {
      final h = _Harness();
      h.provider.response = () => Stream.error(const AiFailure('离线'));
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      await tester.enterText(_key('ai-hub-input'), '失败问题');
      await _tap(tester, 'ai-hub-send');
      expect(find.text('离线'), findsOneWidget);
      await tester.enterText(_key('ai-hub-input'), '未发送的新问题');
      h.provider.response = _Provider.success;
      await tester.tap(find.text(l10n.sendAgain));
      await tester.pumpAndSettle();
      expect(_input(tester), '未发送的新问题');
      expect(h.doc.saved!.conversations.single.draft, '未发送的新问题');
      expect(h.doc.saved!.runs.last.status, AiRunStatus.complete);
      expect(h.doc.saved!.runs.last.question, '失败问题');
      expect(h.provider.calls.length, 2);
    },
  );

  testWidgets(
    'a changed default keeps the draft until the updated model is visible',
    (tester) async {
      final h = _Harness();
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      final credentials = h.credentials;
      credentials.value = AiCredentialCatalog(
        services: credentials.value.services,
        defaultChatServiceId: 'test',
        defaultChatModelId: 'two',
      );
      await tester.enterText(_key('ai-hub-input'), '保留草稿');
      await _tap(tester, 'ai-hub-send');
      expect(h.provider.calls, isEmpty);
      expect(_input(tester), '保留草稿');
      expect(find.textContaining(l10n.chatTargetChanged), findsOneWidget);
      expect(find.textContaining('example.test'), findsOneWidget);
      expect(find.text('模型二'), findsOneWidget);
      await _tap(tester, 'ai-hub-send');
      expect(h.provider.calls, hasLength(1));
      expect(h.doc.saved!.runs.single.modelProfileId, 'two');
    },
  );

  testWidgets(
    'removing the last attachment preserves the draft and sends only its text',
    (tester) async {
      final h = _Harness();
      await tester.pumpWidget(h.app(initial: [h.records.first]));
      await tester.pumpAndSettle();
      await tester.enterText(_key('ai-hub-input'), '与录音无关的问题');
      final chip = _key('ai-attached-a');
      await tester.tap(
        find.descendant(
          of: chip,
          matching: find.byTooltip(
            '${MaterialLocalizations.of(tester.element(chip)).deleteButtonTooltip} · 访谈 a',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(chip, findsNothing);
      expect(_input(tester), '与录音无关的问题');
      await _tap(tester, 'ai-hub-send');
      expect(h.provider.calls.single.single.content, '与录音无关的问题');
      expect(h.doc.saved!.conversations.last.recordIds, isEmpty);
    },
  );

  testWidgets('missing record, empty text and missing default fail locally', (
    tester,
  ) async {
    final h = _Harness(defaultModel: false);
    final initial = [h.records.first];
    await tester.pumpWidget(h.app(initial: initial));
    await tester.pumpAndSettle();
    await tester.enterText(_key('ai-hub-input'), '问题');
    expect(tester.widget<IconButton>(_key('ai-hub-send')).onPressed, isNull);
    await _tap(tester, 'ai-hub-model');
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<Object>, '测试服务 · 模型一'),
    );
    await tester.pumpAndSettle();
    h.empty.add('a');
    await _tap(tester, 'ai-hub-send');
    expect(find.textContaining(l10n.aiHubNoText), findsOneWidget);
    expect(h.provider.calls, isEmpty);
    h.records.removeAt(0);
    await tester.pumpWidget(h.app(initial: initial));
    await tester.pumpAndSettle();
    expect(find.text(l10n.aiHubMissing), findsOneWidget);
    await _tap(tester, 'ai-hub-attach');
    expect(find.text(l10n.aiHubClearScope), findsNothing);
    expect(find.text(l10n.aiHubOrdinary), findsOneWidget);
    await _tap(tester, 'ai-scope-apply');
    expect(_input(tester), '问题');
    expect(h.doc.saved!.conversations.single.records, isEmpty);
  });

  testWidgets(
    '390px detail entry flushes its scoped draft before the system back action',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final h = _Harness();
      final engine = h.services.createChatEngine();
      addTearDown(engine.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                child: const Text('详情问 AI'),
                onPressed: () => Navigator.of(ctx).push<void>(
                  MaterialPageRoute(
                    builder: (ctx) => AiHubPage(
                      engine: engine,
                      services: h.services,
                      recordings: h.records,
                      initialRecords: [h.records.first],
                      onReturnToRecord: () => Navigator.of(ctx).pop(),
                      loadSource: (_) async => throw StateError(
                        'Draft-only work does not load record text',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('详情问 AI'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.aiHubScopedGreeting), findsOneWidget);
      expect(
        tester.getSize(_key('ai-hub-input')).height,
        greaterThanOrEqualTo(48),
      );
      await tester.enterText(_key('ai-hub-input'), '来自详情的草稿');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('详情问 AI'), findsOneWidget);
      expect(h.doc.saved!.conversations.single.recordIds, ['a']);
      expect(h.doc.saved!.conversations.single.draft, '来自详情的草稿');
      expect(h.provider.calls, isEmpty);
    },
  );

  testWidgets(
    'hidden AI composer survives rotation, reduced motion and reactivation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final state = ValueNotifier((visible: true, reduceMotion: false));
      addTearDown(state.dispose);
      final h = _Harness();
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder(
            valueListenable: state,
            builder: (context, mode, _) {
              return MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(disableAnimations: mode.reduceMotion),
                child: IndexedStack(
                  index: mode.visible ? 0 : 1,
                  children: [
                    TickerMode(
                      enabled: mode.visible,
                      child: ExcludeFocus(
                        excluding: !mode.visible,
                        child: AiHubPage(
                          services: h.services,
                          recordings: h.records,
                          active: mode.visible,
                          loadSource: (_) async =>
                              throw StateError('Draft test only'),
                        ),
                      ),
                    ),
                    const SizedBox.expand(),
                  ],
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byKey(
        const ValueKey('ai-hub-input'),
        skipOffstage: false,
      );
      final animation = find.ancestor(
        of: field,
        matching: find.byType(AnimatedSize, skipOffstage: false),
      );
      expect(animation, findsOneWidget);
      const draft = '第一行\n第二行\n第三行';
      await tester.enterText(field, draft);
      await tester.pump(const Duration(milliseconds: 25));
      state.value = (visible: false, reduceMotion: false);
      await tester.pump();
      expect(animation, findsNothing);
      for (final size in [
        const Size(678, 466),
        const Size(874, 402),
        const Size(402, 874),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(animation, findsNothing);
        expect(tester.takeException(), isNull);
      }
      state.value = (visible: true, reduceMotion: true);
      await tester.pumpAndSettle();
      expect(animation, findsNothing);
      expect(_input(tester), draft);
      state.value = (visible: true, reduceMotion: false);
      await tester.pumpAndSettle();
      expect(animation, findsOneWidget);
      expect(_input(tester), draft);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    '320px large type keeps model, multiline composer, send and draft history reachable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final h = _Harness();
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      await tester.enterText(_key('ai-hub-input'), '甲\n乙\n丙\n丁');
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pumpAndSettle();
      expect(_key('ai-hub-send').hitTestable(), findsOneWidget);
      expect(_key('ai-hub-model').hitTestable(), findsOneWidget);
      expect(
        tester.getBottomLeft(_key('ai-hub-model')).dy,
        lessThanOrEqualTo(tester.getTopLeft(_key('ai-hub-input')).dy),
      );
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await _tap(tester, 'ai-hub-history');
      final id = h.doc.saved!.conversations.single.id;
      final item = _key('ai-history-$id');
      await tester.tap(
        find.descendant(
          of: item,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.renameConversation), findsOneWidget);
      expect(find.text(l10n.aiHubExport), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

class _Harness {
  _Harness({bool defaultModel = true, bool includeLocalModel = false}) {
    final service = AiServiceProfile(
      id: 'test',
      name: '测试服务',
      apiKind: AiApiKind.openAiCompatible,
      baseUrl: 'https://example.test/v1',
      models: [
        AiModelProfile(id: 'one', name: '模型一', modelId: 'one'),
        AiModelProfile(id: 'two', name: '模型二', modelId: 'two'),
      ],
    );
    credentials = _Credentials(
      AiCredentialCatalog(
        services: [
          AiServiceCredentials(service, 'test-key'),
          if (includeLocalModel)
            AiServiceCredentials(
              AiServiceProfile(
                id: 'local',
                presetId: 'ollama',
                name: 'Ollama',
                apiKind: AiApiKind.openAiCompatible,
                baseUrl: 'http://127.0.0.1:11434/v1',
                models: [
                  AiModelProfile(
                    id: 'offline',
                    name: '本机模型',
                    modelId: 'offline',
                  ),
                ],
              ),
              '',
            ),
        ],
        defaultChatServiceId: defaultModel ? 'test' : null,
        defaultChatModelId: defaultModel ? 'one' : null,
      ),
    );
    services = AiServices(
      credentials: credentials,
      provider: provider,
      documentStore: (_) => doc,
      chatDocumentStore: doc,
    );
  }
  final records = [
    for (final id in ['a', 'b', 'c'])
      SessionSummary.fromMap({
        'sessionId': id,
        'title': '访谈 $id',
        'state': 'completed',
        'transcriptCount': 1,
      }),
  ];
  final doc = _Store();
  final provider = _Provider();
  late final _Credentials credentials;
  late final AiServices services;
  final sources = <String>[];
  final empty = <String>{};
  final withSpeakers = <String>{};
  Widget app({
    List<SessionSummary>? initial,
    VoidCallback? onReturn,
    List<SessionSummary>? inventory,
    Future<AiSourceSnapshot> Function(String)? source,
    ThemeData? theme,
    Future<void> Function(SessionSummary, {AiCitation? citation})? onOpenRecord,
  }) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    locale: const Locale('zh'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: AiHubPage(
      services: services,
      recordings: inventory ?? records,
      initialRecords: initial,
      onReturnToRecord: onReturn,
      onOpenRecord: onOpenRecord,
      onShareText: (_) async {},
      loadSource: (id) async {
        sources.add(id);
        if (source != null) return source(id);
        return AiSourceSnapshot(
          sessionId: id,
          title: '访谈 $id',
          text: empty.contains(id) ? '' : '文字 $id',
          textLayer: '原文',
          hasGaps: false,
          speakerText: withSpeakers.contains(id)
              ? {
                  'segments': [
                    {
                      'displayNames': ['访谈主持人'],
                      'text': '文字 $id',
                      'startSample': 0,
                      'endSample': 16000,
                    },
                  ],
                }
              : null,
        );
      },
    ),
  );
}

class _Store implements AiDocumentStore {
  AiDocument? saved;
  @override
  Future<AiDocument> read(String sessionId) async =>
      saved ?? AiDocument(sessionId, const []);
  @override
  Future<void> save(AiDocument value) async {
    saved = value;
  }
}

class _Credentials implements AiCredentialStore {
  _Credentials(this.value);
  AiCredentialCatalog value;
  @override
  Future<AiCredentialCatalog> read() async => value;
  @override
  Future<void> save(AiCredentialCatalog catalog) async {
    value = catalog;
  }

  @override
  Future<void> delete() async {
    value = AiCredentialCatalog.empty();
  }
}

class _Provider implements AiProvider {
  final calls = <List<AiMessage>>[];
  Stream<AiStreamEvent> Function() response = success;
  static Stream<AiStreamEvent> success() => Stream.fromIterable([
    const AiStreamEvent(text: '收到'),
    const AiStreamEvent(finished: true),
  ]);
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) {
    calls.add(messages);
    cancellation.check();
    return response();
  }
}
