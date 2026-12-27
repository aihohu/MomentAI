import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/pages/bailian_settings_page.dart';

import 'package:momentai/product/product_theme.dart';

import 'support/acceptance_render.dart';

void main() {
  final output = Platform.environment['MOMENT_BAILIAN_LIVE_OUTPUT'];
  if (output != null) setUpAll(loadAcceptanceFonts);

  test(
    'mixed model language migrates the previous preference and ignores unknown codes',
    () {
      final data = {'id': 'a', 'name': '', 'modelId': bailianParaformerModel};
      BailianSpeechModel read(Map<String, Object> extra) =>
          BailianSpeechModel.fromMap({...data, ...extra});
      expect(read({}).language, BailianLanguage.auto);
      expect(read({'preferCantonese': false}).language, BailianLanguage.auto);
      final legacy = read({'preferCantonese': true});
      expect(legacy.language, BailianLanguage.yue);
      expect(legacy.toMap(), {...data, 'language': 'yue'});
      expect(read({'language': 'invalid'}).language, BailianLanguage.auto);
      expect(
        read({'modelId': bailianModel, 'language': 'yue'}).language,
        BailianLanguage.auto,
      );
      for (final code in ['zh', 'en', 'ja', 'yue', 'ko', 'de', 'fr', 'ru']) {
        expect(read({'language': code}).language.name, code);
      }
    },
  );

  test(
    'language is opt-in per mixed model and retains the existing grant',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      final account = BailianAccount(
        'a',
        '',
        Uri.parse(defaultBailianEndpoint),
        'fixture',
        [
          const BailianSpeechModel('p', bailianParaformerModel, 'A'),
          const BailianSpeechModel('q', bailianParaformerModel, 'B'),
          const BailianSpeechModel('f', bailianModel, 'C'),
        ],
      );
      await settings.storeAccount(account, useCloud: true);
      final previous = settings.connection!;
      expect(previous.language, BailianLanguage.auto);
      await settings.rememberRecordingConsent(previous);
      await settings.selectModel(
        account,
        account.models.first,
        language: BailianLanguage.yue,
      );
      expect(settings.isConfirmedTarget(previous), isFalse);
      await expectLater(
        settings.selectModel(
          account,
          account.models.first,
          language: BailianLanguage.en,
        ),
        throwsA(isA<BailianConfirmationChanged>()),
      );
      final restored = BailianSettings();
      await restored.initialize();
      expect(restored.hasRememberedConsent, isTrue);
      expect(restored.connection!.language, BailianLanguage.yue);
      final saved = restored.selectedAccount!;
      await restored.selectModel(
        saved,
        saved.models[1],
        language: BailianLanguage.de,
      );
      expect(restored.hasRememberedConsent, isFalse);
      expect(restored.connection!.language, BailianLanguage.de);
      final current = restored.selectedAccount!;
      await restored.selectModel(current, current.models.last);
      expect(restored.connection!.language, BailianLanguage.auto);
      await restored.selectModel(current, current.models.first);
      expect(restored.connection!.language, BailianLanguage.yue);
      await restored.selectModel(
        current,
        current.models.first,
        language: BailianLanguage.auto,
      );
      expect(restored.hasRememberedConsent, isFalse);
      final reopened = BailianSettings();
      await reopened.initialize();
      expect(reopened.connection!.language, BailianLanguage.auto);
      expect(reopened.selectedAccount!.models[1].language, BailianLanguage.de);
    },
  );

  test(
    'automatic fallback persists independently of target and consent',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      final target = BailianConnection(
        Uri.parse(defaultBailianEndpoint),
        'fixture',
      );
      await settings.save(useCloud: true, updated: target);
      expect(settings.autoFallback, isTrue);
      await Future.wait([
        settings.rememberRecordingConsent(target),
        settings.setAutoFallback(false),
      ]);
      final reopened = BailianSettings();
      await reopened.initialize();
      expect(reopened.enabled, isTrue);
      expect(reopened.connection!.matches(target), isTrue);
      expect(reopened.hasRememberedConsent, isTrue);
      expect(reopened.autoFallback, isFalse);
      await reopened.save(useCloud: false);
      await reopened.save(useCloud: true);
      expect(reopened.autoFallback, isFalse);
      expect(reopened.hasRememberedConsent, isFalse);
      await reopened.setAutoFallback(true);
      final restored = BailianSettings();
      await restored.initialize();
      expect(restored.autoFallback, isTrue);
      expect(restored.hasRememberedConsent, isFalse);
    },
  );

  test(
    'remembered recording consent is scoped to the confirmed connection',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final original = BailianConnection(
        Uri.parse(defaultBailianEndpoint),
        'synthetic-key',
      );
      final settings = BailianSettings();
      await settings.save(useCloud: true, updated: original);
      expect(settings.hasRememberedConsent, isFalse);
      await settings.rememberRecordingConsent(original);
      final reopened = BailianSettings();
      await reopened.initialize();
      expect(reopened.hasRememberedConsent, isTrue);
      await reopened.resetRecordingConsent();
      expect(reopened.hasRememberedConsent, isFalse);
      await reopened.rememberRecordingConsent(original);
      await reopened.save(
        useCloud: true,
        updated: BailianConnection(original.endpoint, 'rotated'),
      );
      expect(reopened.hasRememberedConsent, isFalse);
      await expectLater(
        reopened.rememberRecordingConsent(original),
        throwsA(isA<BailianConfirmationChanged>()),
      );
    },
  );

  testWidgets('selected connection can restore the recording prompt', (
    t,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final settings = BailianSettings();
    final target = BailianConnection(
      Uri.parse(defaultBailianEndpoint),
      'fixture',
    );
    await settings.save(useCloud: true, updated: target);
    await settings.rememberRecordingConsent(target);
    await t.pumpWidget(
      MaterialApp(
        home: BailianSettingsPage(settings: settings, connectionOnly: true),
      ),
    );
    await t.pumpAndSettle();
    final restore = find.text(l10n.speechRestoreConsent);
    await t.scrollUntilVisible(
      restore,
      230,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(restore);
    await t.pumpAndSettle();
    expect(restore, findsNothing);
    expect(settings.hasRememberedConsent, isFalse);
    expect(settings.enabled, isTrue);
  });

  test(
    'legacy cloud selection preserves address and key, unsupported model fails closed',
    () async {
      const slot = 'momentai.speech.realtime.v1';
      final legacy = {
        'endpoint': defaultBailianEndpoint,
        'key': 'fixture-key',
        'enabled': true,
      };
      FlutterSecureStorage.setMockInitialValues({slot: jsonEncode(legacy)});
      final old = BailianSettings();
      await old.initialize();
      expect(old.enabled, isTrue);
      expect(old.autoFallback, isTrue);
      expect(old.connection!.modelId, bailianModel);
      await expectLater(
        old.save(
          useCloud: true,
          updated: BailianConnection(
            bailianEndpoint('dashscope-intl.aliyuncs.com')!,
            'fixture-key',
            modelId: bailianParaformerModel,
          ),
        ),
        throwsFormatException,
      );
      expect(old.connection!.endpoint, Uri.parse(defaultBailianEndpoint));
      FlutterSecureStorage.setMockInitialValues({
        slot: jsonEncode({...legacy, 'modelId': 'unavailable'}),
      });
      final bad = BailianSettings();
      await bad.initialize();
      expect(bad.loadFailed, isTrue);
      expect(bad.connection, isNull);
    },
  );

  test(
    'legacy upgrade, sibling aliases, reload and removal keep the selected target scoped',
    () async {
      const slot = 'momentai.speech.realtime.v1';
      FlutterSecureStorage.setMockInitialValues({
        slot: jsonEncode({
          'endpoint': defaultBailianEndpoint,
          'key': 'legacy-key',
          'enabled': true,
        }),
      });
      final settings = BailianSettings();
      await settings.initialize();
      final original = settings.selectedAccount!;
      final first = original.models.single;
      final shared =
          BailianAccount(original.id, '共享地址', original.endpoint, original.key, [
            BailianSpeechModel(first.id, first.modelId, '访谈'),
            const BailianSpeechModel('backup', bailianParaformerModel, '会议备用'),
          ]);
      final office = BailianAccount(
        'office',
        '业务空间',
        bailianEndpoint('ws-review.cn-beijing.maas.aliyuncs.com')!,
        'office-key',
        [const BailianSpeechModel('backup', bailianParaformerModel, '会议备用')],
      );
      await Future.wait([
        settings.storeAccount(shared, previous: original),
        settings.storeAccount(office),
      ]);
      expect(settings.enabled, isTrue);
      expect(settings.connection!.displayName, '访谈');
      await settings.selectModel(shared, shared.models.last);
      final restarted = BailianSettings();
      await restarted.initialize();
      expect(restarted.accounts.length, 2);
      expect(restarted.connection!.key, 'legacy-key');
      expect(restarted.connection!.displayName, '会议备用');
      expect(restarted.connection!.profileId, 'backup');
      final edited = restarted.accounts.first, other = restarted.accounts.last;
      await restarted.remove(edited, model: edited.models.first);
      expect(restarted.enabled, isTrue);
      final temporary = other.target(other.models.single, temporary: true);
      expect(restarted.isConfirmedTarget(temporary), isTrue);
      expect(restarted.connection!.key, 'legacy-key');
      await expectLater(
        restarted.storeAccount(edited, previous: edited),
        throwsA(isA<BailianConfirmationChanged>()),
      );
      final updated = BailianAccount(
        other.id,
        other.name,
        other.endpoint,
        'rotated-key',
        other.models,
      );
      await restarted.storeAccount(updated, previous: other);
      expect(restarted.isConfirmedTarget(temporary), isFalse);
      await restarted.remove(restarted.selectedAccount!);
      expect(restarted.enabled, isFalse);
      expect(restarted.accounts.single.id, other.id);
      final reloaded = BailianSettings();
      await reloaded.initialize();
      expect(reloaded.enabled, isFalse);
      expect(reloaded.connection!.key, 'rotated-key');
    },
  );

  for (final w in [390, 320]) {
    testWidgets('$w Bailian address scope, model selection and cancellation', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(w.toDouble(), w == 320 ? 640 : 844);
      t.platformDispatcher.textScaleFactorTestValue = w == 320 ? 1.5 : 1;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      await settings.initialize();
      final theme = buildProductTheme();
      await t.pumpWidget(
        RepaintBoundary(
          key: acceptanceRenderBoundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: output == null ? theme : acceptanceTheme(theme),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => BailianSettingsPage(
                        settings: settings,
                        connectionOnly: true,
                      ),
                    ),
                  ),
                  child: const Text('Setup'),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        expect(f.hitTestable(), findsOneWidget);
        await t.tap(f);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      Future<void> frame(String name) async {
        if (output != null) await saveAcceptanceFrame(t, output, w, name);
      }

      final host = find.byType(TextFormField).first;
      final key = find.byType(TextFormField).last;
      final dropdown = find.byType(DropdownButtonFormField<String>);
      await tap(find.text('Setup'));
      expect(find.text('北京 · 共享地址'), findsOneWidget);
      expect(find.text(l10n.liveGeneral), findsOneWidget);
      expect(find.text(bailianModel), findsOneWidget);
      await frame('shared');
      await t.enterText(key, 'unused-fixture');
      await t.enterText(
        host,
        'https://ws-review.cn-beijing.maas.aliyuncs.com/compatible-mode/v1',
      );
      await t.pumpAndSettle();
      expect(t.widget<TextFormField>(key).controller!.text, isEmpty);
      expect(find.text('北京 · 业务空间 ws-review'), findsOneWidget);
      await tap(dropdown);
      expect(find.text(l10n.liveMixedHint), findsOneWidget);
      await frame('options');
      await tap(find.text(bailianParaformerModel).last);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text(l10n.liveGeneral), findsOneWidget);
      expect(settings.connection, isNull);
      await tap(dropdown);
      await tap(find.text(bailianParaformerModel).last);
      await tap(find.byKey(const ValueKey('live-language-ja')));
      expect(find.text(l10n.speechLanguageJa), findsOneWidget);
      expect(find.text(l10n.liveMixedHint), findsOneWidget);
      expect(settings.connection, isNull);
      await t.enterText(key, 'saved-fixture');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      expect(find.text(l10n.liveMixed), findsOneWidget);
      expect(find.text(bailianParaformerModel), findsOneWidget);
      await frame('workspace');
      await tap(find.text(l10n.save));
      expect(settings.enabled, isFalse);
      final restored = BailianSettings();
      await restored.initialize();
      expect(restored.connection!.modelId, bailianParaformerModel);
      expect(restored.connection!.language, BailianLanguage.ja);
      expect(
        restored.connection!.endpoint.host,
        'ws-review.cn-beijing.maas.aliyuncs.com',
      );
      await tap(find.text('Setup'));
      await t.enterText(host, 'dashscope-intl.aliyuncs.com');
      await t.pumpAndSettle();
      expect(find.text('新加坡 · 共享地址'), findsOneWidget);
      await tap(find.text(l10n.save));
      expect(find.text(l10n.enterSpeechKey), findsOneWidget);
      expect(find.text(l10n.bailianChooseModel), findsOneWidget);
      await tap(dropdown);
      expect(find.text(bailianParaformerModel), findsNothing);
      await tap(find.text(bailianModel).last);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await tap(find.text(l10n.svcDiscard));
      expect(settings.connection!.modelId, bailianParaformerModel);
    });
  }

  testWidgets(
    'configure default, keep key when editing and require a fresh key for another endpoint',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      await settings.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => BailianSettingsPage(settings: settings),
                  ),
                ),
                child: const Text('Settings'),
              ),
            ),
          ),
        ),
      );
      Future<void> open() async {
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
      }

      await open();
      await tester.tap(find.text(l10n.bailianSpeech));
      await tester.pump();
      await tester.tap(find.text(l10n.save));
      await tester.pump();
      expect(find.text(l10n.enterSpeechKey), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).last, 'synthetic-key');
      await tester.tap(find.text(l10n.save));
      await tester.pumpAndSettle();
      final saved = BailianSettings();
      await saved.initialize();
      expect(saved.enabled, isTrue);
      expect(saved.connection!.key, 'synthetic-key');
      await open();
      expect(find.text('synthetic-key'), findsNothing);
      await tester.enterText(
        find.byType(TextFormField).first,
        'https://dashscope-intl.aliyuncs.com',
      );
      await tester.pump();
      await tester.tap(find.text(l10n.save));
      await tester.pump();
      expect(find.text(l10n.enterSpeechKey), findsOneWidget);
      await tester.tap(find.text(l10n.onDeviceSpeech));
      await tester.pump();
      await tester.tap(find.text(l10n.save));
      await tester.pumpAndSettle();
      expect(settings.enabled, isFalse);
      expect(settings.connection!.endpoint.host, 'dashscope.aliyuncs.com');
    },
  );
}
