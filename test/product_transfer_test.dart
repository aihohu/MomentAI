import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/session/session_transfer_gateway.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/session_detail_controller.dart';

import 'support/acceptance_render.dart';
import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';
import 'support/product/transfer.dart';

void main() {
  final shareOutput = Platform.environment['MOMENT_SHARE_ACCEPTANCE_OUTPUT'];
  if (shareOutput != null) {
    setUpAll(loadAcceptanceFonts);
  }

  test(
    'unchanged content polls preserve export while changed sources invalidate it',
    () async {
      final gateway = FakeSessionExperienceGateway();
      final controller = SessionDetailController(
        session: sessionSummary(
          id: 'session_2',
          title: 'Export',
          startedAt: DateTime.utc(2026),
          durationMs: 125000,
        ),
        gateway: gateway,
      );
      addTearDown(controller.dispose);
      final refined = RefinedFullTextDocument.fromMap({
        'sessionId': 'session_2',
        'fullText': 'Saved text',
      });
      gateway.refinementSnapshot = FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: refined,
      );
      final speakers = gateway.speakerDocument(
        sessionId: 'session_2',
        requestedSpeakerCount: 2,
      );
      gateway.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: speakers,
      );
      await controller.refreshContent();
      await controller.generateExport();
      final exported = controller.exportResult;
      expect(exported, isNotNull);
      gateway.refinementSnapshot = FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument.fromMap(refined.toMap()),
      );
      gateway.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: SpeakerDiarizationDocument.fromMap(speakers.toMap()),
      );
      await controller.refreshContent();
      expect(controller.exportResult, same(exported));
      await controller.shareExport();
      expect(gateway.shareCount, 1);
      gateway.refinementSnapshot = FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument.fromMap({
          ...refined.toMap(),
          'fullText': 'Revised text',
        }),
      );
      await controller.refreshContent();
      expect(controller.exportResult, isNull);
      await controller.generateExport();
      gateway.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: speakers.applyEdit(
          const SpeakerEdit.rename('speaker_1', 'Alice'),
        ),
      );
      await controller.refreshContent();
      expect(controller.exportResult, isNull);
      await controller.generateExport();
      gateway.timelineItems.add(captureTranscript(10));
      await controller.refreshContent();
      expect(controller.exportResult, isNull);
    },
  );

  testWidgets(
    'renaming invalidates previous archive and refreshes standalone share title',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = FakeSessionRepository();
      final experience = FakeSessionExperienceGateway();
      await tester.pumpWidget(
        productTestApp(
          repository,
          FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tapDetailMenuAction(tester, const Key('product-session-export'));
      final create = find.byKey(const Key('generate-product-export'));
      await tester.ensureVisible(create);
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(experience.exportCount, 1);
      await tester.binding.handlePopRoute();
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
      await tapDetailMenuAction(tester, const Key('product-session-export'));
      final stale = find
          .byKey(const Key('share-product-export'))
          .evaluate()
          .isNotEmpty;
      final plain = find.byKey(const Key('share-session-text'));
      await tester.ensureVisible(plain);
      await tester.pumpAndSettle();
      await tester.tap(plain);
      await tester.pumpAndSettle();
      final dialogTitle = find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text('新版现场访谈'),
          )
          .evaluate()
          .length;
      final originalTitle = find
          .descendant(of: find.byType(AlertDialog), matching: find.text('现场访谈'))
          .evaluate()
          .length;
      expect(stale, isFalse);
      expect(dialogTitle, 1);
      expect(originalTitle, 0);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('generates verified export summary and opens sharing', (
    tester,
  ) async {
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

    await tapDetailMenuAction(tester, const Key('product-session-export'));
    expect(find.text('分享与导出'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const Key('generate-product-export')),
    );
    await tester.tap(find.byKey(const Key('generate-product-export')));
    await tester.pumpAndSettle();

    expect(experience.exportCount, 1);
    expect(find.text('2.0 MB'), findsOneWidget);
    expect(find.text('5 项'), findsWidgets);
    expect(find.text('精修文字 1 段'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('share-product-export')));
    await tester.tap(find.byKey(const Key('share-product-export')));
    await tester.pumpAndSettle();
    expect(experience.shareCount, 1);
    expect(experience.lastSharedPath, '/tmp/session_2.momentai');
  });

  testWidgets(
    'shares text markdown and audio independently with duplicate protection',
    (tester) async {
      final transfer = FakeTransferGateway();
      final experience = FakeSessionExperienceGateway();
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          experience: experience,
          transfer: transfer,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tapDetailMenuAction(tester, const Key('product-session-export'));
      for (final format in _commonShareFormats) {
        transfer.shareGate = Completer<void>();
        final button = find.byKey(Key('share-session-${format.name}'));
        expect(find.byKey(const Key('share-session-original')), findsNothing);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(transfer.formats.length, format.index);
        final dialog = find.byType(AlertDialog);
        expect(
          find.descendant(of: dialog, matching: find.text('现场访谈')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('confirm-share-record')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
        expect(transfer.formats.last, format);
        expect(transfer.formats.length, format.index + 1);
        expect(transfer.lastSessionId, 'session_2');
        transfer.shareGate!.complete();
        await tester.pumpAndSettle();
      }
      expect(experience.exportCount, 0);
      expect(experience.shareCount, 0);
    },
  );

  testWidgets('standalone Markdown retains cloud words and the repaired gap', (
    tester,
  ) async {
    final transfer = FakeTransferGateway();
    final raw = [
      {
        'kind': 'transcript',
        'segmentId': 'before',
        'sampleOffset': 0,
        'endSample': 16000,
        'text': '原句。',
      },
      {
        'kind': 'event',
        'type': 'bailian_transcription_gap',
        'sampleOffset': 16000,
        'payload': {'fromSample': 16000, 'toSample': 32000},
      },
      {
        'kind': 'event',
        'type': 'bailian_transcription_gap_filled',
        'sampleOffset': 16000,
        'payload': {
          'fromSample': 16000,
          'toSample': 32000,
          'modelId': 'sensevoice',
          'segments': [
            {'startSample': 16000, 'endSample': 32000, 'text': '补齐原话。'},
          ],
        },
      },
    ];
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        experience: FakeSessionExperienceGateway(
          timeline: raw.map(TimelineItem.fromMap).toList(),
        ),
        transfer: transfer,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await tapDetailMenuAction(tester, const Key('product-session-export'));
    await tester.tap(find.byKey(const Key('share-session-markdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-share-record')));
    await tester.pumpAndSettle();
    expect(transfer.formats, [SessionShareFormat.markdown]);
    expect(transfer.lastReadingText, contains('原句。'));
    expect(transfer.lastReadingText, contains('补齐原话。'));
  });

  for (final width in [390, 320]) {
    testWidgets(
      'shares the named imported original only after confirmation at ${width}px',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final transfer = FakeTransferGateway();
        final session = sessionSummary(
          id: 'session_interview',
          title: '周五产品访谈',
          originalAudioName: '访谈.MP3',
          startedAt: DateTime(2026, 8, 18),
          durationMs: 136000,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: productTestApp(
              FakeSessionRepository(initialItems: [session]),
              FakeCaptureGateway(),
              transfer: transfer,
              theme: shareOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_interview')),
        );
        await tester.pumpAndSettle();
        await tapDetailMenuAction(tester, const Key('product-session-export'));
        if (shareOutput != null) {
          await saveAcceptanceFrame(
            tester,
            shareOutput,
            width,
            'imported-share',
          );
        }
        final original = find.byKey(const Key('share-session-original'));
        await tester.ensureVisible(original);
        await tester.pumpAndSettle();
        await tester.tap(original);
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        final confirm = find.byKey(const Key('confirm-share-record'));
        expect(confirm.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(confirm).right,
          lessThanOrEqualTo(width.toDouble()),
        );
        if (shareOutput != null) {
          await saveAcceptanceFrame(
            tester,
            shareOutput,
            width,
            'original-confirm',
          );
        }
        expect(
          find.descendant(of: dialog, matching: find.text('周五产品访谈')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.text('访谈.MP3')),
          findsOneWidget,
        );
        expect(find.text('分享导入时的原文件，保留文件名和文件内已有的信息。'), findsOneWidget);
        await tester.tap(
          find.descendant(of: dialog, matching: find.text('取消')),
        );
        await tester.pumpAndSettle();
        expect(transfer.formats, isEmpty);
        await tester.tap(original);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm-share-record')));
        await tester.pumpAndSettle();
        expect(transfer.formats, [SessionShareFormat.original]);
        expect(transfer.lastReadingText, isNull);
        expect(transfer.lastSessionId, session.sessionId);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'copies the complete share text only on request with duplicate protection',
    (tester) async {
      final transfer = FakeTransferGateway()..readTextGate = Completer<void>();
      final first = '${'甲' * 110}。';
      final second = '${'乙' * 110}。';
      final experience = FakeSessionExperienceGateway(
        timeline: [
          TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 'reading_copy',
            'sampleOffset': 0,
            'endSample': 32000,
            'text': '$first$second',
          }),
        ],
      );
      final clipboardWrites = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardWrites.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          experience: experience,
          transfer: transfer,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tapDetailMenuAction(tester, const Key('product-session-export'));
      expect(find.text('纯文本 TXT'), findsOneWidget);
      expect(transfer.readTextCount, 0);
      expect(clipboardWrites, isEmpty);

      final copy = find.byKey(const Key('copy-session-text'));
      await tester.tap(copy);
      await tester.pump();
      await tester.tap(copy);
      expect(transfer.readTextCount, 1);
      expect(transfer.lastSessionId, 'session_2');
      expect(transfer.lastReadingText, '$first\n\n$second');
      for (final format in _commonShareFormats) {
        final button = tester.widget<OutlinedButton>(
          find.byKey(Key('share-session-${format.name}')),
        );
        expect(button.onPressed, isNull);
      }
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('generate-product-export')),
            )
            .onPressed,
        isNull,
      );
      expect(clipboardWrites, isEmpty);
      expect(find.byKey(const Key('session-copy-notice')), findsNothing);
      transfer.readTextGate!.complete();
      await tester.pumpAndSettle();
      expect(clipboardWrites, [transfer.shareText]);
      expect(find.text('全文已复制。'), findsOneWidget);
      expect(transfer.formats, isEmpty);
      expect(experience.exportCount, 0);
      expect(experience.shareCount, 0);

      transfer.shareGate = Completer<void>();
      await tester.tap(find.byKey(const Key('share-session-text')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-share-record')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(transfer.lastReadingText, '$first\n\n$second');
      expect(find.byKey(const Key('session-copy-notice')), findsNothing);
      expect(tester.widget<OutlinedButton>(copy).onPressed, isNull);
      transfer.shareGate!.complete();
      await tester.pumpAndSettle();
    },
  );

  testWidgets('copy failures are visible and retryable without false success', (
    tester,
  ) async {
    final transfer = FakeTransferGateway()
      ..readTextError = PlatformException(
        code: 'text',
        message: 'raw text failure',
      );
    var failClipboard = true;
    final clipboardWrites = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          if (failClipboard) {
            throw PlatformException(
              code: 'clipboard',
              message: 'raw clipboard failure',
            );
          }
          clipboardWrites.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        transfer: transfer,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await tapDetailMenuAction(tester, const Key('product-session-export'));
    final copy = find.byKey(const Key('copy-session-text'));
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(find.text(l10n.transferReadFailed), findsOneWidget);
    expect(find.textContaining('raw text failure'), findsNothing);
    expect(find.byKey(const Key('session-copy-notice')), findsNothing);
    expect(clipboardWrites, isEmpty);

    transfer.readTextError = null;
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(find.text(l10n.transferCopyFailed), findsOneWidget);
    expect(find.textContaining('raw clipboard failure'), findsNothing);
    expect(find.byKey(const Key('session-copy-notice')), findsNothing);
    expect(clipboardWrites, isEmpty);

    failClipboard = false;
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(clipboardWrites, [transfer.shareText]);
    expect(transfer.readTextCount, 3);
    expect(find.text(l10n.transferCopyFailed), findsNothing);
    expect(find.text('全文已复制。'), findsOneWidget);
  });

  testWidgets(
    'leaving detail while preparing copy does not write the clipboard',
    (tester) async {
      final transfer = FakeTransferGateway()..readTextGate = Completer<void>();
      var clipboardWrites = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') clipboardWrites++;
          return null;
        },
      );
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          transfer: transfer,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tapDetailMenuAction(tester, const Key('product-session-export'));
      await tester.tap(find.byKey(const Key('copy-session-text')));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      transfer.readTextGate!.complete();
      await tester.pumpAndSettle();
      expect(clipboardWrites, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'import requires preview confirmation and opens only one independent copy',
    (tester) async {
      final repository = FakeSessionRepository();
      final transfer = FakeTransferGateway(repository: repository)
        ..commitGate = Completer<void>();
      await tester.pumpWidget(
        productTestApp(repository, FakeCaptureGateway(), transfer: transfer),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home-import')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('choose-session-import')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('choose-session-import')));
      await tester.pumpAndSettle();
      expect(repository.items, hasLength(2));
      expect(transfer.commitCount, 0);
      final conflict = find.text(l10n.aRecordingWithThisIdAlreadyExists);
      final gaps = find.text(l10n.theOriginalRecordingHasConfirmedGapsThe);
      expect(conflict, findsOneWidget);
      expect(gaps, findsOneWidget);
      final source = find.byKey(const Key('session-import-source'));
      expect(
        tester.getTopLeft(conflict).dy,
        lessThan(tester.getTopLeft(source).dy),
      );
      expect(
        tester.getTopLeft(gaps).dy,
        lessThan(tester.getTopLeft(source).dy),
      );
      expect(find.text(l10n.sourceId('session_2')), findsNothing);
      await tester.ensureVisible(source);
      await tester.pumpAndSettle();
      await tester.tap(source);
      await tester.pumpAndSettle();
      expect(find.text(l10n.sourceId('session_2')), findsOneWidget);
      expect(transfer.commitCount, 0);
      await tester.scrollUntilVisible(
        find.byKey(const Key('confirm-session-import')),
        300,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('session-import-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-session-import')));
      await tester.pump();
      expect(transfer.commitCount, 1);
      expect(transfer.asCopy, isTrue);
      expect(find.byKey(const Key('confirm-session-import')), findsNothing);
      transfer.commitGate!.complete();
      await tester.pumpAndSettle();
      expect(repository.items, hasLength(3));
      expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
      expect(find.text('导入副本'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('product-session-detail')), findsNothing);
      expect(find.byKey(const PageStorageKey('product-home')), findsOneWidget);
    },
  );

  testWidgets(
    'ordinary audio previews and saves before transcription is requested',
    (tester) async {
      const channel = MethodChannel('org.hohu.momentai.product/transfer');
      final calls = <MethodCall>[];
      final experience = FakeSessionExperienceGateway();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'commitAudioImport' &&
            call.arguments['title'] == '无效标题') {
          throw PlatformException(code: 'audioInvalidTitle');
        }
        calls.add(call);
        return switch (call.method) {
          'pickAudioImport' => {
            'token': 'chosen',
            'name': '采访.m4a',
            'durationMs': 1600,
            'bytes': 34000,
            'duplicate': false,
          },
          'audioAudition' => {
            'playing': call.arguments['playing'],
            'positionMs': 0,
          },
          'audioPreviewState' => {'playing': false, 'positionMs': 0},
          'audioProgress' => 0.5,
          'commitAudioImport' => {
            'sessionId': 'audio',
            'directory': '/tmp/audio',
            'title': call.arguments['title'],
            'isAudioImport': true,
            'state': 'completed',
            'durationSamples': 25600,
            'durationMs': 1600,
            'chunkCount': 1,
          },
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        productTestApp(
          FakeSessionRepository(),
          FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home-import')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('choose-audio-import')));
      await tester.pumpAndSettle();
      expect(find.text('采访'), findsOneWidget);
      await tester.tap(find.byKey(const Key('audio-audition')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('audio-import-title')),
        '无效标题',
      );
      await tester.tap(find.byKey(const Key('save-audio-import')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.audioInvalidTitle), findsOneWidget);
      final titleField = tester.widget<TextField>(
        find.byKey(const Key('audio-import-title')),
      );
      expect(titleField.decoration!.errorMaxLines, greaterThan(1));
      expect(titleField.decoration!.counterText, isEmpty);
      expect(find.byKey(const Key('audio-audition')), findsOneWidget);
      expect(calls.where((c) => c.method == 'pickAudioImport'), hasLength(1));
      await tester.enterText(
        find.byKey(const Key('audio-import-title')),
        '周末访谈',
      );
      await tester.tap(find.byKey(const Key('save-audio-import')));
      await tester.pumpAndSettle();
      final saved = calls.singleWhere((c) => c.method == 'commitAudioImport');
      expect(saved.arguments, {'token': 'chosen', 'title': '周末访谈'});
      expect(find.text('周末访谈'), findsOneWidget);
      expect(experience.manualRefinementCount, 0);
      await tester.tap(find.byKey(const Key('imported-audio-transcribe')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.localPostTranscription), findsOneWidget);
      await tester.tap(find.text(l10n.speechLanguageAuto));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.languageEnglish).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-fulltext-refinement')));
      await tester.pumpAndSettle();
      expect(experience.lastPostLanguage, PostLanguage.en);
      expect(experience.manualRefinementCount, 1);
      expect(find.byKey(const Key('fulltext-refine-action')), findsOneWidget);
    },
  );

  testWidgets('cancels checked import without adding records', (tester) async {
    final repository = FakeSessionRepository();
    final transfer = FakeTransferGateway(repository: repository);
    await tester.pumpWidget(
      productTestApp(repository, FakeCaptureGateway(), transfer: transfer),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('choose-session-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('choose-session-import')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('cancel-session-import')),
      300,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('session-import-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cancel-session-import')));
    await tester.pumpAndSettle();
    expect(transfer.cancelCount, 1);
    expect(transfer.commitCount, 0);
    expect(repository.items, hasLength(2));
  });

  for (final language in ['zh', 'en']) {
    testWidgets(
      'shows import validation failure and allows a clean retry in $language',
      (tester) async {
        setApplicationLanguage(language);
        addTearDown(() => setApplicationLanguage('zh'));
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = language == 'zh'
            ? const Size(402, 874)
            : const Size(320, 720);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final transfer = FakeTransferGateway()
          ..pickError = PlatformException(
            code: 'transfer_invalid',
            message: 'manifest 文件大小或 SHA-256 校验失败。',
          );
        await tester.pumpWidget(
          productTestApp(
            FakeSessionRepository(),
            FakeCaptureGateway(),
            transfer: transfer,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('home-import')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('choose-session-import')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('choose-session-import')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.transferInvalidArchive), findsOneWidget);
        expect(find.textContaining('SHA-256'), findsNothing);
        expect(find.byKey(const Key('confirm-session-import')), findsNothing);
        transfer.pickError = null;
        await tester.tap(find.byKey(const Key('choose-session-import')));
        await tester.pumpAndSettle();
        final confirm = find.byKey(const Key('confirm-session-import'));
        await tester.scrollUntilVisible(
          confirm,
          240,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('session-import-scroll')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(confirm.hitTestable(), findsOneWidget);
        expect(find.text(l10n.transferInvalidArchive), findsNothing);
        expect(transfer.commitCount, 0);
      },
    );

    testWidgets(
      'post-transcription hides native details and stays retryable in $language',
      (tester) async {
        setApplicationLanguage(language);
        addTearDown(() => setApplicationLanguage('zh'));
        final experience = FakeSessionExperienceGateway()
          ..manualRefinementGate = Completer<void>();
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
        await tapDetailMenuAction(tester, const Key('detail-refine-fulltext'));
        await tester.tap(find.byKey(const Key('confirm-fulltext-refinement')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        experience.manualRefinementGate!.completeError(
          StateError('decoder exception 1729'),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text(l10n.postRunFailed), findsOneWidget);
        expect(find.textContaining('1729'), findsNothing);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tapDetailMenuAction(tester, const Key('detail-refine-fulltext'));
        expect(
          find.byKey(const Key('confirm-fulltext-refinement')),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets('import confirmation stays usable at 390pt and 2x text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final transfer = FakeTransferGateway();
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        transfer: transfer,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('home-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('choose-session-import')));
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
          of: find.byKey(const Key('session-import-scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.tap(find.byKey(const Key('choose-session-import')));
    await tester.pumpAndSettle();
    final confirm = find.byKey(const Key('confirm-session-import'));
    await tester.scrollUntilVisible(confirm, 300, scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(confirm.hitTestable(), findsOneWidget);
    expect(tester.getRect(confirm).right, lessThanOrEqualTo(390));
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(transfer.cancelCount, 1);
  });

  testWidgets('share options fit at 390pt and 2x text', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final transfer = FakeTransferGateway();
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(),
        transfer: transfer,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await tapDetailMenuAction(tester, const Key('product-session-export'));
    for (final format in _commonShareFormats) {
      final button = find.byKey(Key('share-session-${format.name}'));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.getRect(button).right, lessThanOrEqualTo(390));
      await tester.tap(button);
      await tester.pumpAndSettle();
      final confirm = find.byKey(const Key('confirm-share-record'));
      await tester.ensureVisible(confirm);
      expect(confirm.hitTestable(), findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
    }
    expect(transfer.formats, _commonShareFormats);
    final copy = find.byKey(const Key('copy-session-text'));
    await tester.ensureVisible(copy);
    await tester.pumpAndSettle();
    expect(copy.hitTestable(), findsOneWidget);
    expect(tester.getRect(copy).right, lessThanOrEqualTo(390));
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(transfer.readTextCount, 1);
    expect(tester.takeException(), isNull);
  });
}

const _commonShareFormats = [
  SessionShareFormat.text,
  SessionShareFormat.markdown,
  SessionShareFormat.audio,
];
