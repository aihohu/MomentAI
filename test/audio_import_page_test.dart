import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/pages/audio_import_page.dart';

void main() {
  test(
    'post language is saved independently of the interface locale',
    () async {
      final root = await Directory.systemTemp.createTemp('post-language-test');
      addTearDown(() => root.delete(recursive: true));
      final first = PostLanguagePreference(directory: () async => root);
      await first.initialize();
      expect(first.value, PostLanguage.auto);
      await first.write(PostLanguage.yue);
      final reopened = PostLanguagePreference(directory: () async => root);
      await reopened.initialize();
      expect(reopened.value, PostLanguage.yue);
    },
  );

  testWidgets('duplicate audio at 320 px allows cancelling an in-flight save', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const channel = MethodChannel('org.hohu.momentai.product/transfer');
    final saving = Completer<Map<String, Object?>>();
    final messenger = tester.binding.defaultBinaryMessenger;
    var commits = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'pickAudioImport':
          return {
            'token': 'duplicate',
            'name': '会议录音-今天的访谈.m4a',
            'bytes': 98765,
            'durationMs': 7000,
            'duplicate': true,
          };
        case 'commitAudioImport':
          commits++;
          return saving.future;
        case 'audioProgress':
          return 0.4;
        case 'interruptAudioImport':
          saving.completeError(PlatformException(code: 'audioCancelled'));
          return null;
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: const AudioImportPage(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
      ),
    );
    await tester.pumpAndSettle();
    final save = find.byKey(const Key('save-audio-import'));
    expect(find.text(l10n.audioImportDuplicate), findsOneWidget);
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(commits, 1);
    expect(find.text(l10n.audioImportSaving), findsOneWidget);
    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();
    expect(find.text(l10n.audioImportCancelled), findsOneWidget);
    expect(find.text(l10n.chooseAnotherFile), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
