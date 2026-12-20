import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_ports.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/asr/speech_usage.dart';
import 'package:momentai/core/capture/capture_gateway.dart';
import 'package:momentai/core/models/local_model_manager.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/core/models/local_model_runtime.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/core/session/session_repository.dart';
import 'package:momentai/core/session/session_transfer_gateway.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/domain/audio/playback_snapshot.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/l10n/language_controller.dart';
import 'package:momentai/main.dart';
import 'package:momentai/poc/poc_bridge.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/app_coordinator.dart';
import 'package:momentai/product/appearance_preference.dart';
import 'package:momentai/product/local_search.dart';
import 'package:momentai/product/pages/local_models_page.dart';
import 'package:momentai/product/post_recording_ai_preference.dart';
import 'package:momentai/product/product_formatters.dart';
import 'package:momentai/product/product_shell.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/session_detail_controller.dart';
import 'package:momentai/product/widgets/product_timeline_card.dart';
import 'package:momentai/product/widgets/searchable_full_text.dart';
import 'package:momentai/product/widgets/virtual_full_text.dart';

import 'support/acceptance_render.dart';

void main() {
  final styleOutput = Platform.environment['MOMENT_VISUAL_REVIEW_OUTPUT'];
  final bailianOutput = Platform.environment['MOMENT_BAILIAN_LIVE_OUTPUT'];
  final missingModelOutput =
      Platform.environment['MOMENT_MISSING_REALTIME_OUTPUT'];
  final speakerOutput =
      Platform.environment['MOMENT_SPEAKER_ACCEPTANCE_OUTPUT'];
  final playerOutput = Platform.environment['MOMENT_PLAYER_ACCEPTANCE_OUTPUT'];
  final citationOutput =
      Platform.environment['MOMENT_CITATION_ACCEPTANCE_OUTPUT'];
  final storageOutput =
      Platform.environment['MOMENT_STORAGE_ACCEPTANCE_OUTPUT'];
  final privacyOutput =
      Platform.environment['MOMENT_PRIVACY_ACCEPTANCE_OUTPUT'];
  final summaryOutput =
      Platform.environment['MOMENT_SUMMARY_ACCEPTANCE_OUTPUT'];
  final gapOutput = Platform.environment['MOMENT_GAP_ACCEPTANCE_OUTPUT'];
  final shareOutput = Platform.environment['MOMENT_SHARE_ACCEPTANCE_OUTPUT'];
  final usageOutput = Platform.environment['MOMENT_USAGE_ACCEPTANCE_OUTPUT'];
  final archiveSearchOutput =
      Platform.environment['MOMENT_ARCHIVE_SEARCH_ACCEPTANCE_OUTPUT'];
  if ([
    styleOutput,
    bailianOutput,
    missingModelOutput,
    speakerOutput,
    playerOutput,
    citationOutput,
    storageOutput,
    privacyOutput,
    summaryOutput,
    gapOutput,
    shareOutput,
    usageOutput,
    archiveSearchOutput,
  ].any((output) => output != null)) {
    setUpAll(loadAcceptanceFonts);
  }

  for (final width in [402, 390, 320]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'compact capture controls stay in place at $width in ${brightness.name}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(
            width.toDouble(),
            width == 320
                ? 640
                : width == 402
                ? 874
                : 844,
          );
          tester.platformDispatcher.textScaleFactorTestValue = width == 320
              ? 1.5
              : 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final theme = buildProductTheme(
            brightness: brightness,
          ).copyWith(platform: TargetPlatform.iOS);
          final capture = _FakeCaptureGateway()
            ..timelineItems.add(_interviewTimeline().first);
          final app = _testApp(
            _FakeSessionRepository(
              initialItems: [
                _summary(
                  id: 'interview',
                  title: '周五产品访谈',
                  thoughtCount: 1,
                  startedAt: DateTime(2026, 12, 12, 10, 30),
                  durationMs: 136000,
                ),
                _summary(
                  id: 'audio-file',
                  title: '春季新品包装评审',
                  originalAudioName: '春季评审.m4a',
                  startedAt: DateTime(2026, 12, 12, 9, 30),
                  durationMs: 1938000,
                ),
                _summary(
                  id: 'with-gap',
                  title: '和设计师聊品牌方向',
                  imageCount: 2,
                  thoughtCount: 1,
                  bookmarkCount: 1,
                  hasTranscriptionGaps: true,
                  startedAt: DateTime(2026, 12, 11, 16, 20),
                  durationMs: 1445000,
                ),
              ],
            ),
            capture,
            experience: _FakeSessionExperienceGateway(
              playbackDurationMs: 136000,
              timeline: _interviewTimeline(),
            ),
            theme: styleOutput == null ? theme : acceptanceTheme(theme),
            appearancePreference: AppearancePreference(),
          );
          final languages = LanguageController(
            store: _MemoryLanguagePreferences(),
            systemLocale: () => const Locale('zh'),
            nativeSync: (_) async {},
          );
          addTearDown(languages.dispose);
          await tester.pumpWidget(
            LanguageScope(
              controller: languages,
              child: RepaintBoundary(key: acceptanceRenderBoundary, child: app),
            ),
          );
          await tester.pumpAndSettle();
          Future<void> frame(String name) async {
            expect(tester.takeException(), isNull);
            if (styleOutput != null) {
              await saveAcceptanceFrame(
                tester,
                styleOutput,
                width,
                '${brightness.name}-$name',
              );
            }
          }

          await frame('home');
          await tester.tap(find.byKey(const Key('product-session-interview')));
          await tester.pumpAndSettle();
          await frame('detail');
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('tab-ai')));
          await tester.pumpAndSettle();
          await frame('ai');
          await tester.tap(find.byType(NavigationDestination).at(2));
          await tester.pumpAndSettle();
          await frame('settings');
          await tester.tap(find.byKey(const Key('settings-appearance')));
          await tester.pumpAndSettle();
          await frame('appearance');
          await tester.tap(find.byKey(const ValueKey('appearance-system')));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(NavigationDestination).first);
          await tester.pumpAndSettle();
          if (width == 402) {
            const insets = FakeViewPadding(top: 62, bottom: 34);
            tester.view.padding = insets;
            tester.view.viewPadding = insets;
            addTearDown(tester.view.resetPadding);
            addTearDown(tester.view.resetViewPadding);
            await tester.pumpAndSettle();
          }
          await _startProductCapture(tester);
          await tester.tap(find.byKey(const Key('product-capture-thought')));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('product-thought-input')),
            '优先验证首次配置体验。',
          );
          await tester.pumpAndSettle();
          final saveThought = find.byKey(const Key('save-product-thought'));
          await tester.ensureVisible(saveThought);
          await tester.tap(saveThought);
          await tester.pumpAndSettle();
          expect(capture.thoughts, ['优先验证首次配置体验。']);
          final timer = find.byKey(const Key('product-capture-duration'));
          final wave = find.byKey(const Key('capture-state-wave'));
          final clockRect = tester.getRect(timer);
          final waveRect = tester.getRect(wave);
          expect(waveRect.width, lessThanOrEqualTo(32));
          expect(waveRect.height, lessThanOrEqualTo(10));
          expect(waveRect.top, greaterThanOrEqualTo(clockRect.bottom));
          final finish = find.byKey(const Key('end-product-recording'));
          final pause = find.byKey(const Key('toggle-product-recording-pause'));
          final transportBounds = tester.getRect(pause);
          final endBounds = tester.getRect(finish);
          expect(
            find.descendant(
              of: pause,
              matching: find.text(l10n.capturePauseLabel),
            ),
            findsOneWidget,
          );
          expect(
            tester.getSize(finish).height,
            closeTo(tester.getSize(pause).height, 1),
          );
          if (width == 402) {
            final notes = tester.getRect(
              find.byKey(const Key('product-capture-thought')),
            );
            expect(endBounds.top - notes.bottom, inInclusiveRange(12, 16));
            expect(transportBounds.left, 32);
            expect(transportBounds.width, 104);
            expect(endBounds.left - transportBounds.right, 16);
            expect(endBounds.width, 218);
            expect(width - endBounds.right, 32);
            expect(clockRect.top, greaterThanOrEqualTo(62));
            expect(tester.getRect(finish).bottom, lessThanOrEqualTo(840));
            expect(tester.getRect(pause).bottom, lessThanOrEqualTo(840));
            await tester.pump(const Duration(seconds: 5));
            await tester.pumpAndSettle();
          }
          await frame('recording');
          await tester.tap(
            find.byKey(const Key('toggle-product-recording-pause')),
          );
          await tester.pumpAndSettle();
          expect(capture.current.state, 'paused');
          expect(
            find.descendant(
              of: pause,
              matching: find.text(l10n.captureResumeLabel),
            ),
            findsOneWidget,
          );
          expect(tester.getRect(pause), transportBounds);
          expect(tester.getRect(finish), endBounds);
          expect(tester.getRect(timer), clockRect);
          expect(tester.getRect(wave), waveRect);
          for (final action in ['photo', 'thought', 'bookmark']) {
            final button = find.byKey(ValueKey('product-capture-$action'));
            expect(button.hitTestable(), findsOneWidget);
            expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
          }
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
          await frame('paused');
          if (width == 402) {
            await tester.tap(finish);
            await tester.pumpAndSettle();
            expect(
              find
                  .byKey(const Key('confirm-end-product-recording'))
                  .hitTestable(),
              findsOneWidget,
            );
            await tester.tap(find.text(l10n.cancel));
            await tester.pumpAndSettle();
            expect(capture.current.state, 'paused');
          }
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets('capture actions remain reachable with large English labels', (
    tester,
  ) async {
    setApplicationLanguage('en');
    addTearDown(() => setApplicationLanguage('zh'));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), capture, theme: buildProductTheme()),
    );
    await tester.pumpAndSettle();
    await _startProductCapture(tester);
    final toggle = find.byKey(const Key('toggle-product-recording-pause'));
    final finish = find.byKey(const Key('end-product-recording'));
    for (final label in ['Pause', 'Resume']) {
      expect(
        find.descendant(of: toggle, matching: find.text(label)),
        findsOneWidget,
      );
      expect(toggle.hitTestable(), findsOneWidget);
      expect(finish.hitTestable(), findsOneWidget);
      expect(tester.getSize(finish).height, tester.getSize(toggle).height);
      expect(tester.takeException(), isNull);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
    expect(capture.current.state, 'recording');
    expect(capture.recordingResumeCount, 1);
  });

  test(
    'unchanged content polls preserve export while changed sources invalidate it',
    () async {
      final gateway = _FakeSessionExperienceGateway();
      final controller = SessionDetailController(
        session: _summary(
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
      final speakers = gateway._speakerDocument(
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
      gateway.timelineItems.add(_captureTranscript(10));
      await controller.refreshContent();
      expect(controller.exportResult, isNull);
    },
  );

  for (final language in ['en', 'zh']) {
    for (final size in [
      const Size(466, 678),
      const Size(678, 466),
      const Size(669, 951),
      const Size(951, 669),
      const Size(402, 874),
      const Size(874, 402),
      const Size(1032, 1376),
      const Size(1376, 1032),
      const Size(508, 1376),
      const Size(320, 1024),
    ]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'home keeps long records clear of its action at $size / $scale ($language)',
          (tester) async {
            setApplicationLanguage(language);
            addTearDown(() => setApplicationLanguage('zh'));
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final capture = _FakeCaptureGateway();
            final repository = _FakeSessionRepository(
              initialItems: List.generate(
                6,
                (index) => _summary(
                  id: 'long_$index',
                  title: language == 'en'
                      ? 'Product design conversation about recording, learning and lasting memories $index'
                      : '关于记录、学习与长久记忆的产品设计讨论和周末灵感随想 $index',
                  startedAt: DateTime(2026, 11, 14 - index, 9),
                  durationMs: 444000 + index * 1000,
                  imageCount: 1,
                  bookmarkCount: 1,
                ),
              ),
            );
            await tester.pumpWidget(_testApp(repository, capture));
            await tester.pumpAndSettle();
            final action = find.byKey(const Key('product-primary-action'));
            final list = find.byKey(const PageStorageKey('product-home'));
            final viewport = tester.getRect(list);
            expect(viewport.contains(tester.getCenter(action)), isTrue);
            expect(action.hitTestable(), findsOneWidget);
            // Reach the third card's metadata, including in short landscape windows.
            final duration = find.textContaining('07:26');
            await tester.scrollUntilVisible(
              duration,
              160,
              scrollable: find
                  .descendant(of: list, matching: find.byType(Scrollable))
                  .first,
            );
            await tester.pumpAndSettle();
            final metadata = tester.getRect(duration);
            expect(metadata.top, greaterThanOrEqualTo(viewport.top));
            expect(metadata.bottom, lessThanOrEqualTo(viewport.bottom));
            expect(metadata.overlaps(tester.getRect(action)), isFalse);
            await tester.tap(duration);
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('product-session-detail')),
              findsOneWidget,
            );
            await tester.tap(find.byType(BackButton));
            await tester.pumpAndSettle();
            await tester.tap(action);
            await tester.pumpAndSettle();
            expect(capture.startTitles, hasLength(1));
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final language in ['zh', 'en']) {
    testWidgets(
      'playback stays readable and reachable at 320pt and 2x text ($language)',
      (tester) async {
        setApplicationLanguage(language);
        addTearDown(() => setApplicationLanguage('zh'));
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _testApp(_FakeSessionRepository(), _FakeCaptureGateway()),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('product-session-session_2')),
            150,
            scrollable: find
                .descendant(
                  of: find.byKey(const PageStorageKey('product-home')),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('product-session-session_2')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('product-playback-toggle')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          for (final key in [
            'product-playback-position',
            'product-playback-status',
          ]) {
            final label = find.byKey(Key(key));
            expect(label, findsOneWidget);
            expect(
              find.ancestor(of: label, matching: find.byType(FittedBox)),
              findsNothing,
            );
            expect(tester.getRect(label).right, lessThanOrEqualTo(320));
          }
          for (final key in [
            'product-playback-toggle',
            'product-playback-back15',
            'product-playback-forward15',
            'product-playback-sound',
            'product-playback-speed',
            'product-session-ai',
          ]) {
            final rect = tester.getRect(find.byKey(Key(key)));
            expect(rect.width, greaterThanOrEqualTo(48));
            expect(rect.height, greaterThanOrEqualTo(48));
            expect(rect.bottom, lessThanOrEqualTo(568));
          }
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await tester.tap(find.byKey(const Key('product-playback-sound')));
          await tester.pumpAndSettle();
          await tester.ensureVisible(
            find.byKey(const Key('product-playback-stop')),
          );
          await tester.tap(find.byKey(const Key('product-playback-stop')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await tester.tap(
            find.text(language == 'en' ? 'Settings' : '设置').last,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.tap(find.text(language == 'en' ? 'Home' : '首页').last);
          await tester.pumpAndSettle();
          await _startProductCapture(tester);
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('end-product-recording')).hitTestable(),
            findsOneWidget,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  for (final width in [402, 390, 320]) {
    testWidgets('record summary reviews the actual destination at ${width}px', (
      tester,
    ) async {
      tester.view.physicalSize = Size(
        width.toDouble(),
        width == 320
            ? 640
            : width == 402
            ? 874
            : 844,
      );
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = width == 320
          ? 1.5
          : 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final deepSeek = AiServiceCredentials(
        AiServiceProfile(
          id: 'deepseek',
          name: 'DeepSeek',
          apiKind: AiApiKind.openAiCompatible,
          baseUrl: 'https://api.deepseek.com',
          models: [
            AiModelProfile(id: 'work', name: '工作', modelId: 'demo-text-model'),
          ],
        ),
        'test-key',
      );
      final lan = AiServiceCredentials(
        AiServiceProfile(
          id: 'lan',
          presetId: 'ollama',
          name: '工作室 Ollama',
          apiKind: AiApiKind.openAiCompatible,
          baseUrl: 'http://192.168.1.20:11434/v1',
          models: [
            AiModelProfile(id: 'qwen', name: '访谈助手', modelId: 'qwen-demo'),
          ],
        ),
        '',
      );
      AiCredentialCatalog catalog(AiServiceCredentials selected) =>
          AiCredentialCatalog(
            services: [deepSeek, lan],
            defaultSummaryServiceId: selected.service.id,
            defaultSummaryModelId: selected.service.models.single.id,
          ).withRemoteProcessingConsent(granted: true);
      final credentials = _ShellCredentials(catalog(deepSeek));
      final store = _ShellAiDocument();
      final provider = _InterviewAiProvider(['访谈总结'].iterator);
      final services = AiServices(
        credentials: credentials,
        provider: provider,
        documentStore: (_) => store,
      );
      final session = _summary(
        id: 'session_2',
        title: '周五产品访谈',
        startedAt: DateTime(2026, 11, 27),
        durationMs: 136000,
        status: SessionStatus.completedWithGaps,
      );
      final experience = _FakeSessionExperienceGateway(
        playbackDurationMs: 136000,
        timeline: _interviewTimeline(),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: acceptanceRenderBoundary,
          child: _testApp(
            _FakeSessionRepository(initialItems: [session]),
            _FakeCaptureGateway(),
            experience: experience,
            aiServices: services,
            theme: summaryOutput == null
                ? null
                : acceptanceTheme(buildProductTheme()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String key) async {
        final button = find.byKey(ValueKey(key));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      await tap('product-session-session_2');
      await tap('product-session-actions');
      expect(find.text('管理记录'), findsNothing);
      expect(
        find.byKey(const Key('export-product-session-action')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('delete-product-session')).hitTestable(),
        findsOneWidget,
      );
      expect(find.text(l10n.rename), findsOneWidget);
      expect(find.text(l10n.deleteRecording), findsOneWidget);
      expect(find.text(l10n.shareAndExport), findsOneWidget);
      if (summaryOutput != null) {
        await saveAcceptanceFrame(tester, summaryOutput, width, 'menu');
      }
      await tap('product-session-export');
      expect(find.byKey(const Key('share-session-text')), findsOneWidget);
      expect(find.byKey(const Key('generate-product-export')), findsOneWidget);
      if (summaryOutput != null) {
        await saveAcceptanceFrame(tester, summaryOutput, width, 'share');
      }
      await tester.ensureVisible(
        find.byKey(const Key('generate-product-export')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('generate-product-export')).hitTestable(),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap('detail-ai-summary-tab');
      expect(find.textContaining('DeepSeek · 工作'), findsOneWidget);
      expect(find.textContaining('《周五产品访谈》'), findsOneWidget);
      expect(
        find.textContaining('https://api.deepseek.com/chat/completions'),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const Key('ai-summary-model-picker')),
      );
      await tester.pumpAndSettle();
      if (summaryOutput != null) {
        await saveAcceptanceFrame(tester, summaryOutput, width, 'scope');
      }
      expect(
        find.descendant(
          of: find.byKey(const Key('ai-generate')),
          matching: find.text('AI 总结'),
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(const Key('ai-generate')));
      await tester.pumpAndSettle();
      if (summaryOutput != null) {
        await saveAcceptanceFrame(tester, summaryOutput, width, 'send');
      }
      credentials.catalog = catalog(lan);
      await tap('ai-generate');
      expect(store.last, isNull);
      expect(find.text(l10n.summaryReviewChanged), findsOneWidget);
      expect(
        find.textContaining('192.168.1.20:11434/v1/chat/completions'),
        findsOneWidget,
      );
      await tap('ai-generate');
      final run = store.last!.runs.single;
      expect(run.endpoint, lan.service.endpoint.toString());
      expect(run.text, '访谈总结');
      expect(provider.lastPayload, contains('先确认配置流程'));
      expect(provider.lastPayload, isNot(contains('优先验证首次配置体验')));
      expect(run.status, AiRunStatus.complete);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'detail player keeps the interview position at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320
              ? 640
              : width == 402
              ? 874
              : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        if (width == 402 && defaultTargetPlatform == TargetPlatform.iOS) {
          const insets = FakeViewPadding(top: 62, bottom: 34);
          tester.view.padding = insets;
          tester.view.viewPadding = insets;
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewPadding);
        }
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        const durationMs = 136000;
        final bookmark = TimelineItem.fromMap({
          'kind': 'captureEvent',
          'eventId': 'mark_14',
          'type': 'bookmark',
          'captureState': 'committed',
          'sampleOffset': 14 * 16000,
          'atMs': 14000,
        });
        final experience = _FakeSessionExperienceGateway(
          playbackDurationMs: durationMs,
          timeline: [..._interviewTimeline(), bookmark]
            ..sort((a, b) => a.sampleOffset.compareTo(b.sampleOffset)),
        );
        final app = _testApp(
          _FakeSessionRepository(
            initialItems: [
              _summary(
                id: 'session_2',
                title: '周五产品访谈',
                startedAt: DateTime(2026, 11, 27),
                durationMs: durationMs,
              ),
            ],
          ),
          _FakeCaptureGateway(),
          experience: experience,
          theme: playerOutput == null
              ? null
              : acceptanceTheme(buildProductTheme()),
        );
        await tester.pumpWidget(
          RepaintBoundary(key: acceptanceRenderBoundary, child: app),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String id) async {
          await tester.tap(find.byKey(ValueKey(id)));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        Future<void> changeView(String tab) async {
          final scrollable = find
              .descendant(
                of: find.byKey(const Key('product-session-detail')),
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is Scrollable && w.axisDirection == AxisDirection.down,
                ),
              )
              .first;
          await tester.scrollUntilVisible(
            find.byKey(Key(tab)),
            -180,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();
          await tap(tab);
        }

        await tap('product-session-session_2');
        final play = find.byKey(const Key('product-playback-toggle'));
        final isIos =
            Theme.of(tester.element(play)).platform == TargetPlatform.iOS;
        final target = isIos ? 44.0 : 48.0;
        expect(
          tester.getSize(play),
          const Size.square(ProductMetrics.rowHeight),
        );
        final slider = tester.getRect(
          find.byKey(const Key('product-playback-slider')),
        );
        final elapsed = tester.getRect(
          find.byKey(const Key('product-playback-position')),
        );
        final total = tester.getRect(
          find.byKey(const Key('product-playback-status')),
        );
        expect(elapsed.left, closeTo(width - total.right, 1));
        expect(elapsed.right, lessThan(total.left));
        expect(elapsed.top, closeTo(total.top, 1));
        if (width >= 390) {
          expect(
            elapsed.left,
            closeTo(slider.left + ProductMetrics.inlineGap, 1),
          );
          expect(
            total.right,
            closeTo(slider.right - ProductMetrics.inlineGap, 1),
          );
        }
        expect(elapsed.top, greaterThan(slider.center.dy));
        expect(tester.getCenter(play).dx, closeTo(width / 2, 1));
        final actions = [
          'product-playback-speed',
          'product-playback-back15',
          'product-playback-toggle',
          'product-playback-forward15',
          'product-session-ai',
        ];
        for (final id in ['product-playback-sound', ...actions]) {
          final control = find.byKey(Key(id));
          expect(control.hitTestable(), findsOneWidget, reason: id);
          expect(
            tester.getSize(control).width,
            greaterThanOrEqualTo(target),
            reason: id,
          );
          expect(
            tester.getSize(control).height,
            greaterThanOrEqualTo(target),
            reason: id,
          );
        }
        Rect rect(String id) => tester.getRect(find.byKey(Key(id)));
        final back = rect('product-playback-back15');
        final forward = rect('product-playback-forward15');
        final sound = rect('product-playback-sound');
        final speed = rect('product-playback-speed');
        final toggle = tester.getRect(play);
        final ask = rect('product-session-ai');
        expect(back.right, lessThan(slider.left));
        expect(forward.left, greaterThan(slider.right));
        expect(back.center.dy, closeTo(slider.center.dy, 1));
        expect(forward.center.dy, closeTo(slider.center.dy, 1));
        expect(
          slider.left - back.right,
          closeTo(forward.left - slider.right, 1),
        );
        expect(toggle.top, greaterThanOrEqualTo(elapsed.bottom));
        expect(speed.center.dy, closeTo(toggle.center.dy, 1));
        expect(sound.center.dy, closeTo(toggle.center.dy, 1));
        expect(ask.center.dy, closeTo(toggle.center.dy, 1));
        expect(
          speed.left - sound.right,
          greaterThanOrEqualTo(ProductMetrics.inlineGap),
        );
        expect(speed.right, lessThan(toggle.left));
        expect(ask.left, greaterThan(toggle.right));
        if (width >= 390) {
          expect(ask.width, greaterThanOrEqualTo(104));
          expect(
            toggle.left - speed.right,
            closeTo(ask.left - toggle.right, 1),
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('product-session-ai')),
              matching: find.text(l10n.homeAskAi),
            ),
            findsOneWidget,
          );
        }
        await tap('product-playback-forward15');
        expect(experience.lastPlaybackSample, -1);
        await tap('product-playback-back15');
        await tap('product-playback-forward15');
        if (playerOutput != null) {
          await saveAcceptanceFrame(
            tester,
            playerOutput,
            width,
            isIos ? 'detail-ios' : 'detail',
          );
        }
        final mark = find.byKey(const Key('product-timeline-mark_14'));
        final list = find
            .descendant(
              of: find.byKey(const Key('product-session-detail')),
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first;
        await tester.scrollUntilVisible(mark, 160, scrollable: list);
        final markFill = tester.widget<Material>(mark).color;
        expect(markFill, tester.element(mark).productColors.tertiaryContainer);
        await tap('product-playback-speed');
        expect(find.byKey(const Key('playback-volume-slider')), findsNothing);
        await tap('playback-speed-1.25');
        await tap('product-playback-toggle');
        expect(experience.current.isPlaying, isTrue);
        expect(experience.current.positionMs, 15000);
        expect(experience.lastStartSpeed, 1.25);
        await tap('product-playback-speed');
        await tap('playback-speed-1.5');
        expect(experience.speedUpdates, [1.5]);
        expect(experience.current.isPlaying, isTrue);
        expect(experience.current.positionMs, 15000);
        await tap('product-playback-back15');
        expect(experience.current.positionMs, 0);
        expect(experience.current.isPlaying, isTrue);
        await tap('product-playback-forward15');
        await tap('product-playback-toggle');
        expect(experience.current.isPaused, isTrue);
        await changeView('detail-fulltext-tab');
        final fullTextMark = find.byKey(const Key('fulltext-event-mark_14'));
        await tester.scrollUntilVisible(fullTextMark, 160, scrollable: list);
        final markBox =
            tester.widget<Container>(fullTextMark).decoration as BoxDecoration;
        expect(markBox.color, markFill);
        expect(experience.current.positionMs, 15000);
        await changeView('detail-ai-summary-tab');
        expect(experience.current.isPaused, isTrue);
        expect(experience.current.positionMs, 15000);
        await changeView('detail-timeline-tab');
        expect(experience.current.positionMs, 15000);
        await tap('product-playback-speed');
        await tap('playback-speed-0.75');
        expect(experience.speedUpdates, [1.5, 0.75]);
        expect(experience.current.isPaused, isTrue);
        expect(experience.current.positionMs, 15000);
        await tap('product-playback-sound');
        expect(find.byKey(const Key('playback-speed-1.25')), findsNothing);
        expect(find.byKey(const Key('playback-volume-slider')), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tap('product-session-ai');
        expect(find.byKey(const Key('ai-attached-session_2')), findsOneWidget);
        await tester.tap(find.byTooltip(l10n.aiHubBackToRecording));
        await tester.pumpAndSettle();
        expect(play, findsOneWidget);
        expect(experience.current.positionMs, 15000);
        // Exercise both clamps while paused, without relying on a native timer.
        experience.emitPlaybackPosition(2000 * 16, state: 'paused');
        await tester.pump();
        await tap('product-playback-back15');
        expect(experience.current.positionMs, 0);
        experience.emitPlaybackPosition(
          (durationMs - 1000) * 16,
          state: 'paused',
        );
        await tester.pump();
        await tap('product-playback-forward15');
        expect(experience.current.positionMs, durationMs);
        expect(experience.current.isPaused, isTrue);
        final scrubber = tester.getRect(
          find.byKey(const Key('product-playback-slider')),
        );
        await tester.dragFrom(
          Offset(scrubber.right - 6, scrubber.center.dy),
          Offset(-scrubber.width / 2 + 6, 0),
        );
        await tester.pumpAndSettle();
        expect(experience.current.positionMs, closeTo(durationMs / 2, 1000));
        expect(experience.current.isPaused, isTrue);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  testWidgets(
    'playback sound panel adjusts, boosts, restores and survives reopening',
    (tester) async {
      final experience = _FakeSessionExperienceGateway();
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-playback-sound')));
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(
        find.byKey(const Key('playback-volume-slider')),
      );
      slider.onChanged!(0.35);
      await tester.pumpAndSettle();
      expect(experience.soundSettings.volume, 0.35);
      await tester.tap(find.byKey(const Key('playback-enhancement-switch')));
      await tester.pumpAndSettle();
      expect(experience.soundSettings.enhanced, isFalse);
      Navigator.of(
        tester.element(find.byKey(const Key('playback-volume-slider'))),
      ).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      expect(experience.soundSettings.volume, 0.35);
      await tester.tap(find.byKey(const Key('product-playback-sound')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Slider>(find.byKey(const Key('playback-volume-slider')))
            .value,
        0.35,
      );
      await tester.tap(find.byKey(const Key('playback-sound-reset')));
      await tester.pumpAndSettle();
      expect(experience.soundSettings.volume, 1);
      expect(experience.soundSettings.enhanced, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'full text note search plays the capture anchor and returns to its timeline event',
    (tester) async {
      final experience = _FakeSessionExperienceGateway();
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      await tester.enterText(
        find.byKey(const Key('detail-search-field')),
        '现场随想',
      );
      await tester.pumpAndSettle();
      expect(find.text('1/1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-search-play')));
      await tester.pumpAndSettle();
      expect(experience.lastAnchorId, 'evt_thought_product');
      expect(experience.lastPlaybackSample, 32000);
      expect(experience.lastAnchorType, 'thought');
      await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      final jump = find.byKey(
        const ValueKey('fulltext-event-timeline-evt_thought_product'),
      );
      await tester.ensureVisible(jump);
      await tester.tap(jump);
      await tester.pumpAndSettle();
      expect(find.byType(VirtualFullText), findsNothing);
      final card = find.byKey(
        const ValueKey('product-timeline-evt_thought_product'),
      );
      expect(card.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'complete Bailian text opens directly with manual retranscription in more',
    (tester) async {
      final experience = _FakeSessionExperienceGateway(
        timeline: [
          TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 's1',
            'source': 'bailian',
            'isFinal': true,
            'text': '访谈已经结束。',
            'sampleOffset': 0,
            'endSample': 16000,
          }),
        ],
      );
      final repository = _FakeSessionRepository(
        initialItems: [
          _summary(
            id: 'cloud',
            title: '访谈',
            startedAt: DateTime(2026, 9, 20),
            durationMs: 1000,
            transcriptCount: 1,
          ),
        ],
      );
      await tester.pumpWidget(
        _testApp(repository, _FakeCaptureGateway(), experience: experience),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-cloud')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SearchableFullText>(find.byType(SearchableFullText)).text,
        '访谈已经结束。',
      );
      expect(find.byKey(const Key('fulltext-refine-action')), findsNothing);
      await _tapDetailMenuAction(tester, const Key('detail-refine-fulltext'));
      expect(find.text(l10n.transcribeRecordingAgain), findsOneWidget);
      expect(experience.manualRefinementCount, 0);
    },
  );

  testWidgets(
    'saved long recording requires confirmation before manual refinement and disables repeats',
    (tester) async {
      final experience = _FakeSessionExperienceGateway()
        ..manualRefinementGate = Completer<void>();
      final repository = _FakeSessionRepository(
        initialItems: [
          _summary(
            id: 'long',
            title: 'Long imported recording',
            startedAt: DateTime(2026, 9, 20),
            durationMs: 11137200,
          ),
        ],
      );
      await tester.pumpWidget(
        _testApp(repository, _FakeCaptureGateway(), experience: experience),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-long')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-refine-fulltext'));
      expect(
        find.text(
          '${l10n.manualRefinementExplanation}\n\n${l10n.manualRefinementLongRecording}',
        ),
        findsOneWidget,
      );
      expect(experience.manualRefinementCount, 0);
      await tester.tap(find.text(l10n.cancel).last);
      await tester.pumpAndSettle();
      expect(experience.manualRefinementCount, 0);
      await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('fulltext-refine-action')),
      );
      await tester.tap(find.byKey(const Key('fulltext-refine-action')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-fulltext-refinement')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(experience.manualRefinementCount, 1);
      expect(experience.lastRefinementForce, isFalse);
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('fulltext-refine-action')))
            .onPressed,
        isNull,
      );
      expect(
        find.byKey(const Key('transcript-processing-banner')),
        findsOneWidget,
      );
      experience.manualRefinementGate!.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('transcript-processing-banner')),
        findsNothing,
      );
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('fulltext-refine-action')))
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [390, 320]) {
    testWidgets(
      'repair just one cloud gap from the timeline at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        const start = 123 * 16000;
        const end = 130 * 16000;
        final gap = TimelineItem.fromMap({
          'kind': 'event',
          'type': 'bailian_transcription_gap',
          'sequence': 8,
          'sampleOffset': start,
          'payload': {'fromSample': start, 'toSample': end},
        });
        final experience = _GapRepairExperience([
          if (width == 390)
            TimelineItem.fromMap({
              'kind': 'transcript',
              'segmentId': 'before',
              'sampleOffset': 110 * 16000,
              'endSample': 120 * 16000,
              'text': '先核对访谈中的配置。',
            }),
          gap,
        ]);
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(
                initialItems: [
                  _summary(
                    id: 'session_2',
                    title: '周五产品访谈',
                    durationMs: 136000,
                    startedAt: DateTime(2026, 11, 27),
                  ),
                ],
              ),
              _FakeCaptureGateway(),
              experience: experience,
              theme: gapOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pumpAndSettle();
        final fill = find.byKey(ValueKey('fill-gap-${gap.playbackId}'));
        await tester.scrollUntilVisible(
          fill,
          170,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('product-session-detail')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.ensureVisible(fill);
        await tester.pumpAndSettle();
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'gap');
        }
        await tester.tap(fill);
        await tester.pumpAndSettle();
        expect(find.text(l10n.fillTranscriptGapHint), findsOneWidget);
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'confirm');
        }
        await tester.tap(find.text(l10n.cancel).last);
        await tester.pumpAndSettle();
        expect(experience.requests, isEmpty);
        await tester.tap(fill);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm-gap-repair')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(experience.requests.single.gap, (start: start, end: end));
        final cancel = find.text(l10n.cancelPostTranscription);
        await tester.ensureVisible(cancel);
        await tester.tap(cancel);
        experience.completion.complete();
        await tester.pumpAndSettle();
        expect(experience.requests.single.cancelled, isTrue);
        await tester.ensureVisible(fill);
        await tester.tap(fill);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm-gap-repair')));
        await tester.pump();
        experience.completion.complete();
        await tester.pumpAndSettle();
        expect(fill, findsNothing);
        final restored = find.text('下周一起核对记录。');
        await tester.ensureVisible(restored);
        await tester.pumpAndSettle();
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'filled');
        }
        await tester.tap(restored);
        await tester.pumpAndSettle();
        expect(experience.lastPlaybackSample, start);
        expect(experience.requests.length, 2);
        final fullText = find.byKey(const Key('detail-fulltext-tab'));
        await tester.ensureVisible(fullText);
        await tester.tap(fullText);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('下周一起核对记录。', findRichText: true),
          findsWidgets,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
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
      final experience = _FakeSessionExperienceGateway(timeline: timeline);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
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
      await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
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

  testWidgets(
    'English home settings and models remain usable at 390pt and 2x text',
    (tester) async {
      setApplicationLanguage('en');
      addTearDown(() => setApplicationLanguage('zh'));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final modelRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('momentai-l10n-models-'),
      ))!;
      addTearDown(
        () => tester.runAsync(() => modelRoot.delete(recursive: true)),
      );
      final models = _modelCenterForWidget(modelRoot);
      await tester.runAsync(models.initialize);
      await tester.runAsync(models.dismissRefinementSuggestion);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          localModelManager: models,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final model = find.byKey(const Key('product-model-version'));
      await tester.scrollUntilVisible(model, 250);
      await tester.ensureVisible(model);
      await tester.pumpAndSettle();
      expect(model.hitTestable(), findsOneWidget);
      await tester.tap(model);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(LocalTranscriptionModelsPage), findsOneWidget);
      expect(find.textContaining('Mandarin'), findsWidgets);
    },
  );

  testWidgets(
    'open recording updates cached speaker labels after locale changes',
    (tester) async {
      final languages = LanguageController(
        store: _MemoryLanguagePreferences(),
        systemLocale: () => const Locale('zh'),
        nativeSync: (_) async {},
      );
      await languages.initialize();
      addTearDown(languages.dispose);
      addTearDown(() => setApplicationLanguage('zh'));
      final experience = _FakeSessionExperienceGateway();
      experience.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: experience._speakerDocument(
          sessionId: 'session_2',
          requestedSpeakerCount: 1,
        ),
      );
      final home = MomentAIProductShell(
        captureGateway: _FakeCaptureGateway(),
        sessionRepository: _FakeSessionRepository(),
        sessionExperienceGateway: experience,
        systemGateway: _FakeProductSystemGateway(),
        transferGateway: _FakeTransferGateway(),
      );
      await tester.pumpWidget(
        LanguageScope(
          controller: languages,
          child: AnimatedBuilder(
            animation: languages,
            builder: (context, _) => MaterialApp(
              locale: languages.locale,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: buildProductTheme(),
              home: home,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      expect(find.text('说话人 1'), findsWidgets);
      await languages.select(AppLanguage.en);
      await tester.pumpAndSettle();
      expect(find.text('Speaker 1'), findsWidgets);
      expect(find.text('说话人 1'), findsNothing);
      expect(experience.speakerSnapshot.document!.labels.names, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'switching language keeps an active capture and navigation alive',
    (tester) async {
      final languages = LanguageController(
        store: _MemoryLanguagePreferences(),
        systemLocale: () => const Locale('zh'),
        nativeSync: (_) async {},
      );
      await languages.initialize();
      addTearDown(languages.dispose);
      addTearDown(() => setApplicationLanguage('zh'));
      final capture = _FakeCaptureGateway();
      final home = MomentAIProductShell(
        captureGateway: capture,
        sessionRepository: _FakeSessionRepository(),
        sessionExperienceGateway: _FakeSessionExperienceGateway(),
        systemGateway: _FakeProductSystemGateway(),
        transferGateway: _FakeTransferGateway(),
      );
      await tester.pumpWidget(
        LanguageScope(
          controller: languages,
          child: AnimatedBuilder(
            animation: languages,
            builder: (context, _) => MaterialApp(
              locale: languages.locale,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              theme: buildProductTheme(),
              home: home,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _startProductCapture(tester);
      final original = tester.state(
        find.byType(MomentAIProductShell, skipOffstage: false),
      );
      final sessionId = capture.current.sessionId;
      await languages.select(AppLanguage.en);
      await tester.pumpAndSettle();
      expect(capture.current.sessionId, sessionId);
      expect(capture.startTitles, hasLength(1));
      expect(capture.stopCount, 0);
      expect(capture.recordingPauseCount, 0);
      expect(
        tester.state(find.byType(MomentAIProductShell, skipOffstage: false)),
        same(original),
      );
      expect(find.text('Recording'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'speaker edits invalidate cached archives and cannot race a share',
    () async {
      final gateway = _FakeSessionExperienceGateway();
      final controller = SessionDetailController(
        session: _summary(
          id: 'session_2',
          title: '样例',
          startedAt: DateTime.utc(2026, 9, 10),
          durationMs: 125000,
        ),
        gateway: gateway,
      );
      addTearDown(controller.dispose);
      final original = gateway._speakerDocument(
        sessionId: 'session_2',
        requestedSpeakerCount: 2,
      );
      controller.speakerDiarization = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: original,
      );
      await controller.generateExport();
      expect(controller.exportResult, isNotNull);
      expect(
        await controller.editSpeakers(
          original,
          const SpeakerEdit.rename('speaker_1', '小林'),
        ),
        isTrue,
      );
      expect(controller.exportResult, isNull);
      await controller.shareExport();
      expect(gateway.shareCount, 0);
      controller.sharing = true;
      expect(
        await controller.editSpeakers(
          controller.speakerDiarization.document!,
          const SpeakerEdit.undo(),
        ),
        isFalse,
      );
      await controller.deleteSpeakerDiarization();
      expect(gateway.speakerDeletionCount, 0);
      controller.sharing = false;
      await controller.generateExport();
      controller.speakerDiarizationBusy = true;
      await controller.shareExport();
      expect(gateway.shareCount, 0);
    },
  );

  test('SessionSummary parses native product fields', () {
    final summary = SessionSummary.fromMap({
      'sessionId': 'session_1',
      'directory': '/tmp/session_1',
      'title': '用户访谈',
      'state': 'completed_with_gaps',
      'startedAtWall': '2026-08-17T12:00:00Z',
      'stoppedAtWall': '2026-08-17T12:10:00Z',
      'durationSamples': 160000,
      'durationMs': 10000,
      'chunkCount': 10,
      'transcriptCount': 4,
      'imageCount': 2,
      'thoughtCount': 1,
      'bookmarkCount': 3,
      'recoveryCount': 1,
      'hasConfirmedGaps': true,
      'exportAvailable': true,
    });

    expect(summary.status, SessionStatus.completedWithGaps);
    expect(summary.anchorCount, 6);
    expect(summary.hasConfirmedGaps, isTrue);
    expect(summary.exportAvailable, isTrue);
    expect(summary.showAudioGapWarning, isTrue);
  });

  testWidgets(
    'an interrupted recording stays distinct from confirmed damage on reopen',
    (tester) async {
      final recovered = SessionSummary.fromMap({
        'sessionId': 'interrupted-tail',
        'directory': '/tmp/interrupted-tail',
        'state': 'completed_with_gaps',
        'title': '待核对的录音',
        'startedAtWall': '2026-08-17T12:00:00Z',
        'durationMs': 12000,
        'durationSamples': 192000,
        'hasConfirmedGaps': true,
        'recoveryCount': 1,
        'recoveryGapUnconfirmed': true,
        'exportAvailable': true,
      });
      expect(recovered.showAudioGapWarning, isFalse);
      expect(recovered.status, SessionStatus.completedWithGaps);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(initialItems: [recovered]),
          _FakeCaptureGateway(),
          experience: _FakeSessionExperienceGateway(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining(l10n.recoveryInterrupted), findsOneWidget);
      expect(find.textContaining(l10n.homeOriginalAudioGap), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('product-session-interrupted-tail')),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.recoveryInterrupted), findsOneWidget);
      expect(find.text(l10n.hasGaps), findsNothing);
      expect(
        find.text(l10n.thisRecordingHasConfirmedGapsTheTimeline),
        findsNothing,
      );
    },
  );

  testWidgets(
    'renaming invalidates previous archive and refreshes standalone share title',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _FakeSessionRepository();
      final experience = _FakeSessionExperienceGateway();
      await tester.pumpWidget(
        _testApp(repository, _FakeCaptureGateway(), experience: experience),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('product-session-export'));
      final create = find.byKey(const Key('generate-product-export'));
      await tester.ensureVisible(create);
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(experience.exportCount, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('rename-product-session'));
      await tester.enterText(
        find.byKey(const Key('rename-product-session-input')),
        '新版现场访谈',
      );
      await tester.tap(find.byKey(const Key('save-product-session-name')));
      await tester.pumpAndSettle();
      expect(repository.renameCount, 1);
      expect(find.text('新版现场访谈'), findsWidgets);
      await _tapDetailMenuAction(tester, const Key('product-session-export'));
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
  testWidgets('return to 25th recording after search', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final xp = _CountReads();
    final repository = _FakeSessionRepository(
      initialItems: List.generate(
        40,
        (i) => _summary(
          id: 's$i',
          title: '访谈 $i',
          startedAt: DateTime(2026, 12, 14).subtract(Duration(hours: i)),
          durationMs: 65000,
        ),
      ),
    );
    await tester.pumpWidget(
      _testApp(
        repository,
        _FakeCaptureGateway(),
        experience: xp,
        theme: buildProductTheme().copyWith(platform: TargetPlatform.iOS),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('records-search-field'));
    await tester.enterText(field, '访谈');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final view = find.byKey(const PageStorageKey('product-home'));
    final scroll = find
        .descendant(of: view, matching: find.byType(Scrollable))
        .first;
    final row = find.byKey(const ValueKey('home-row-s24'));
    await tester.scrollUntilVisible(row, 350, scrollable: scroll);
    await tester.pumpAndSettle();
    double offset() => tester.state<ScrollableState>(scroll).position.pixels;
    final start = offset();
    expect(start, greaterThan(1000));
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-session-actions')), findsOneWidget);
    final reads = xp.reads;
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(
      offset(),
      closeTo(start, 1),
      reason: 'keep position when backing out of details',
    );
    expect(xp.reads, reads);
    expect(row.hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('tab-ai')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.home_outlined));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(offset(), closeTo(start, 1));
    expect(xp.reads, reads);
    expect(row.hitTestable(), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    final beforeRemoval = xp.reads;
    repository.items.removeWhere((r) => r.sessionId == 's2');
    repository.items[3] = _copySummary(repository.items[3], title: 'changed');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(row.hitTestable(), findsOneWidget);
    expect(xp.reads, beforeRemoval);
    await tester.tap(row);
    await tester.pumpAndSettle();
    repository.items.removeWhere((r) => r.sessionId == 's24');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(row, findsNothing);
    expect(find.byKey(const ValueKey('home-row-s25')), findsOneWidget);
  });

  for (final path in ['menu', 'back', 'disabled', 'replaced']) {
    testWidgets(
      'automatic summary checks preference after leaving detail via $path',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(402, 874);
        addTearDown(tester.view.reset);
        final recordedAt = DateTime.now();
        final title = defaultSessionTitle(recordedAt);
        final repo = _FakeSessionRepository(
          initialItems: [
            _summary(
              id: 'session_active',
              title: title,
              startedAt: recordedAt,
              durationMs: 2000,
            ),
          ],
        );
        const reply =
            '## 录音标题\n春季包装评审\n## 一句话结论\n保留米白底色。\n## 简短概览\n讨论了茶叶包装。\n## 关键要点\n- 印刷样张\n## 主要结论\n- 保留底色';
        final delayedPreference = _SlowPost()..automatic = true;
        final provider = _InterviewAiProvider([reply].iterator);
        final store = _ShellAiDocument();
        await tester.pumpWidget(
          _testApp(
            repo,
            _FakeCaptureGateway(),
            postRecordingAiPreference: delayedPreference,
            experience: _FakeSessionExperienceGateway(
              timeline: _interviewTimeline(),
            ),
            aiServices: AiServices(
              credentials: _ShellCredentials(_postRecordingCatalog('first')),
              provider: provider,
              documentStore: (_) => store,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _startProductCapture(tester);
        await tester.tap(find.byKey(const Key('end-product-recording')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm-end-product-recording')),
        );
        await tester.pumpAndSettle();

        if (path == 'menu') {
          await tester.tap(find.byKey(const Key('product-session-actions')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('detail-search-toggle')), findsOneWidget);
        } else {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('product-session-actions')),
            findsNothing,
          );
        }
        if (path == 'disabled') await delayedPreference.setAutomatic(false);
        if (path == 'replaced') {
          repo.items[0] = _summary(
            id: 'session_active',
            title: '另一次访谈',
            startedAt: recordedAt.add(const Duration(days: 1)),
            durationMs: 2000,
          );
        }
        delayedPreference.gate.complete();
        await tester.pumpAndSettle();
        if (path == 'menu') {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        final shouldGenerate = path == 'menu' || path == 'back';
        expect(provider.lastPayload.isNotEmpty, shouldGenerate);
        expect(store.last?.runs.length ?? 0, shouldGenerate ? 1 : 0);
        expect(find.byKey(const Key('post-ai-generate')), findsNothing);
      },
    );
  }
  for (final width in [402, 390, 320]) {
    testWidgets(
      'long recording keeps cloud controls and per-record reading position at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320
              ? 640
              : width == 402
              ? 874
              : 844,
        );
        tester.view.devicePixelRatio = 1;
        if (width == 402) {
          const insets = FakeViewPadding(top: 62, bottom: 34);
          tester.view.padding = insets;
          tester.view.viewPadding = insets;
        }
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final capture = _CloudControlCapture()
          ..timelineItems.addAll(List.generate(100, _captureTranscript));
        final settings = BailianSettings()
          ..enabled = true
          ..connection = BailianConnection(
            Uri.parse(defaultBailianEndpoint),
            'synthetic',
          );
        final bridge = _CloudControlBridge(capture);
        final live = BailianRecording(
          bridge,
          settings,
          localModelReady: () => true,
          localWorkerActive: (_) => capture.current.localFromSample != null,
          connect: (_) async => throw const SocketException('offline'),
          retryDelay: const Duration(minutes: 1),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(),
              capture,
              bailian: live,
              theme: gapOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _startProductCapture(tester);
        if (width == 402) {
          final agree = find.widgetWithText(
            FilledButton,
            l10n.recordConfirmCloudStart,
          );
          final local = find.widgetWithText(TextButton, l10n.localRecordOption);
          expect(agree.hitTestable(), findsOneWidget);
          expect(local.hitTestable(), findsOneWidget);
          expect(tester.getRect(agree).top, greaterThanOrEqualTo(62));
          expect(tester.getRect(local).bottom, lessThanOrEqualTo(840));
        }

        await tester.ensureVisible(
          find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
        );
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
        );
        await tester.pumpAndSettle();
        final stop = find.byKey(const Key('capture-stop-cloud'));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(stop.hitTestable(), findsOneWidget);
        expect(
          find.byKey(const Key('capture-switch-local')).hitTestable(),
          findsOneWidget,
        );
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'long');
        }
        expect(
          find.byKey(const ValueKey('product-timeline-capture_transcript_99')),
          findsOneWidget,
        );
        final captureList = find.byKey(const Key('product-capture-page'));
        final position = tester
            .state<ScrollableState>(
              find.descendant(
                of: captureList,
                matching: find.byType(Scrollable),
              ),
            )
            .position;
        if (width == 320) {
          expect(find.text(l10n.captureEndShort), findsOneWidget);
          expect(
            tester.widget<Text>(find.text(l10n.captureEndShort)).semanticsLabel,
            l10n.captureEndLabel,
          );
        }
        await tester.drag(captureList, const Offset(0, 330));
        await tester.pumpAndSettle();
        final beforeRouteChange = position.pixels;
        expect(beforeRouteChange, greaterThan(0));
        await tester.tap(stop);
        await tester.pumpAndSettle();
        expect(capture.current.state, 'recording');
        expect(find.text(l10n.speechCloudStopped), findsOneWidget);
        final local = find.byKey(const Key('capture-switch-local'));
        expect(position.pixels, closeTo(beforeRouteChange, 1));
        expect(local.hitTestable(), findsOneWidget);
        await tester.tap(local);
        await tester.pumpAndSettle();
        expect(capture.current.state, 'recording');
        expect(find.text(l10n.speechLocalAfterCloud), findsOneWidget);
        expect(position.pixels, closeTo(beforeRouteChange, 1));
        expect(bridge.calls, [false, true]);
        expect(settings.enabled, isTrue);
        expect(capture.stopCount, 0);
        await tester.pumpWidget(const SizedBox());
        live.dispose();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final width in [402, 390, 320]) {
    testWidgets(
      'cloud recording controls keep audio running at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320
              ? 640
              : width == 402
              ? 874
              : 844,
        );
        tester.view.devicePixelRatio = 1;
        if (width == 402) {
          const insets = FakeViewPadding(top: 62, bottom: 34);
          tester.view.padding = insets;
          tester.view.viewPadding = insets;
        }
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final capture = _CloudControlCapture();
        final settings = BailianSettings()
          ..enabled = true
          ..connection = BailianConnection(
            Uri.parse(defaultBailianEndpoint),
            'synthetic',
          );
        final bridge = _CloudControlBridge(capture);
        final live = BailianRecording(
          bridge,
          settings,
          localModelReady: () => true,
          localWorkerActive: (_) => capture.current.localFromSample != null,
          connect: (_) async => throw const SocketException('offline'),
          retryDelay: const Duration(minutes: 1),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(),
              capture,
              bailian: live,
              theme: gapOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _startProductCapture(tester);
        if (width == 402) {
          final agree = find.widgetWithText(
            FilledButton,
            l10n.recordConfirmCloudStart,
          );
          final local = find.widgetWithText(TextButton, l10n.localRecordOption);
          expect(agree.hitTestable(), findsOneWidget);
          expect(local.hitTestable(), findsOneWidget);
          expect(tester.getRect(agree).top, greaterThanOrEqualTo(62));
          expect(tester.getRect(local).bottom, lessThanOrEqualTo(840));
        }
        if (gapOutput != null) {
          await saveAcceptanceFrame(tester, gapOutput, width, 'consent');
        }
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
        );
        await tester.tap(
          find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
        );
        await tester.pumpAndSettle();
        final stop = find.byKey(const Key('capture-stop-cloud'));
        await tester.ensureVisible(stop);
        await tester.pumpAndSettle();
        expect(stop.hitTestable(), findsOneWidget);
        if (gapOutput != null) {
          await saveAcceptanceFrame(
            tester,
            gapOutput,
            width,
            'recording-offline',
          );
        }
        await tester.tap(stop);
        await tester.pumpAndSettle();
        expect(capture.current.state, 'recording');
        expect(find.text(l10n.speechCloudStopped), findsOneWidget);
        final local = find.byKey(const Key('capture-switch-local'));
        await tester.ensureVisible(local);
        await tester.pumpAndSettle();
        await tester.tap(local);
        await tester.pumpAndSettle();
        expect(capture.current.state, 'recording');
        expect(find.text(l10n.speechLocalAfterCloud), findsOneWidget);
        expect(bridge.calls, [false, true]);
        expect(settings.enabled, isTrue);
        expect(capture.stopCount, 0);
        if (gapOutput != null) {
          await saveAcceptanceFrame(
            tester,
            gapOutput,
            width,
            'recording-local',
          );
        }
        await tester.pumpWidget(const SizedBox());
        live.dispose();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final width in [390, 320]) {
    testWidgets(
      'service usage distinguishes empty, unknown and deduplicated retries at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        Finder fact(String label) => find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == label,
        );
        final workspace = _ShellAiDocument();
        final linked = _ShellAiDocument();
        var failRead = false;
        final speech = <SpeechUsage>[];
        final services = AiServices(
          credentials: _ShellCredentials(),
          provider: _UnusedProvider(),
          chatDocumentStore: workspace,
          readSpeechUsage: (_) => Stream.fromIterable(speech),
          documentStore: (_) {
            if (failRead) throw const FormatException();
            return linked;
          },
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(),
              _FakeCaptureGateway(),
              aiServices: services,
              theme: usageOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _openSettingsItem(tester, 'settings-usage');
        expect(find.text(l10n.usageNoRequests), findsOneWidget);
        expect(find.text(l10n.usageNoSpeechReceipts), findsOneWidget);
        if (usageOutput != null) {
          await saveAcceptanceFrame(tester, usageOutput, width, 'empty');
        }
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        final entry = AiRun(
          id: 'summary-1',
          kind: AiRunKind.summary,
          status: AiRunStatus.failed,
          question: '',
          text: '',
          sourceFingerprint: '',
          textLayer: '',
          hasGaps: false,
          model: 'demo-text-model',
          endpoint: 'https://api.deepseek.com',
          createdAt: DateTime(2026, 11, 27, 10, 8),
        );
        final retry = AiRun(
          id: 'summary-2',
          kind: AiRunKind.summary,
          status: AiRunStatus.complete,
          question: '',
          text: '',
          sourceFingerprint: '',
          textLayer: '',
          hasGaps: false,
          model: 'demo-text-model',
          endpoint: 'https://api.deepseek.com',
          createdAt: DateTime(2026, 11, 27, 10, 9),
          totalTokens: 554,
        );
        speech.add(
          SpeechUsage(
            id: 'attempt-1',
            startedAt: DateTime(2026, 11, 27, 10, 2),
            sentSamples: 2064000,
            status: SpeechAttemptStatus.failed,
          ),
        );
        workspace.last = AiDocument(aiChatWorkspaceId, [entry, retry]);
        linked.last = AiDocument('record', [retry]);
        failRead = true;
        await tester.tap(find.byKey(const Key('settings-usage')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.usagePartial), findsOneWidget);
        failRead = false;
        await tester.tap(find.text(l10n.retry));
        await tester.pumpAndSettle();
        expect(find.text(l10n.usagePartial), findsNothing);
        expect(fact('${l10n.usageRequests} · 2'), findsOneWidget);
        expect(fact('${l10n.usageMissing} · 1'), findsNWidgets(2));
        expect(fact('${l10n.usageTokens} · 554'), findsOneWidget);
        await tester.tap(find.text('DeepSeek'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('usage-attempt-summary-2')),
          findsOneWidget,
        );
        expect(find.textContaining(l10n.failed), findsOneWidget);
        if (usageOutput != null) {
          await saveAcceptanceFrame(tester, usageOutput, width, 'retry');
        }
        await tester.tap(find.text('DeepSeek'));
        await tester.pumpAndSettle();
        final provider = find.text(l10n.bailianSpeech);
        await tester.ensureVisible(provider);
        await tester.tap(provider);
        await tester.pumpAndSettle();
        final task = find.byKey(const Key('usage-speech-attempt-1'));
        await tester.ensureVisible(task);
        await tester.pumpAndSettle();
        final detail = find.descendant(
          of: task,
          matching: fact('${l10n.usageAudioSent} · 129 s'),
        );
        expect(detail, findsOneWidget);
        expect(
          find.descendant(
            of: task,
            matching: fact('${l10n.usageAudioReported} · ${l10n.usageUnknown}'),
          ),
          findsOneWidget,
        );
        if (usageOutput != null) {
          await saveAcceptanceFrame(tester, usageOutput, width, 'speech');
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final width in [390, 320]) {
    testWidgets(
      'missing realtime model offers cancel, one recording, and download at ${width}px',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final manager = _MissingRealtimeModel();
        addTearDown(manager.dispose);
        final capture = _FakeCaptureGateway();
        final system = _FakeProductSystemGateway();
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(
                activeSessionTranscriptCount: 0,
                initialItems: [
                  _summary(
                    id: 'r1',
                    title: '周五产品访谈',
                    startedAt: DateTime(2026, 11, 27),
                    durationMs: 136000,
                    imageCount: 2,
                    bookmarkCount: 1,
                  ),
                  _summary(
                    id: 'r2',
                    title: '用户访谈 · 第二轮',
                    startedAt: DateTime(2026, 11, 26),
                    durationMs: 1122000,
                    originalAudioName: '访谈.m4a',
                  ),
                ],
              ),
              capture,
              system: system,
              experience: _FakeSessionExperienceGateway(
                timeline: capture.timelineItems,
                playbackDurationMs: 2000,
              ),
              localModelManager: manager,
              theme: missingModelOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> press(String key) async {
          final control = find.byKey(Key(key));
          await tester.ensureVisible(control);
          await tester.tap(control);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        Future<void> frame(String name) async {
          if (missingModelOutput != null) {
            await saveAcceptanceFrame(tester, missingModelOutput, width, name);
          }
        }

        await press('home-record');
        expect(find.byKey(const Key('record-model-missing')), findsOneWidget);
        expect(find.text(l10n.recordModelNeeded), findsOneWidget);
        expect(capture.startTitles, isEmpty);
        expect(system.requestedPermissions, isEmpty);
        await frame('missing');
        await press('record-model-cancel');
        expect(capture.startTitles, isEmpty);
        await press('home-record');
        await press('record-model-audio-only');
        expect(capture.startedWithCloud, isFalse);
        expect(capture.current.recordingOnly, isTrue);
        expect(
          manager.snapshot.activeRealtimeModelId,
          bilingualRealtimeModelId,
        );
        expect(manager.downloads, 0);
        expect(find.text(l10n.recordOnlyState), findsOneWidget);
        await frame('record-only');
        await press('toggle-product-recording-pause');
        expect(capture.current.recordingOnly, isTrue);
        await press('product-capture-bookmark');
        await press('toggle-product-recording-pause');
        await press('end-product-recording');
        await press('confirm-end-product-recording');
        expect(capture.bookmarkCount, 1);
        expect(capture.stopCount, 1);
        expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
        await press('detail-fulltext-tab');
        final transcribe = find.byKey(const Key('fulltext-refine-action'));
        expect(tester.widget<TextButton>(transcribe).onPressed, isNotNull);
        expect(
          find.descendant(
            of: transcribe,
            matching: find.text(l10n.transcribeRecording),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(transcribe);
        await tester.pumpAndSettle();
        expect(transcribe.hitTestable(), findsOneWidget);
        await press('fulltext-refine-action');
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(l10n.localPostTranscription),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text(l10n.cancel).last);
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await press('home-record');
        expect(find.byKey(const Key('record-model-missing')), findsOneWidget);
        await tester.tap(find.byKey(const Key('record-model-download')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(manager.downloads, 1);
        expect(capture.startTitles, hasLength(1));
        expect(find.byKey(const Key('record-model-audio-only')), findsNothing);
        await frame('downloading');
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          closeTo(.4, .001),
        );
        manager.failDownload();
        await tester.pumpAndSettle();
        expect(capture.startTitles, hasLength(1));
        expect(find.text('连接中断'), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const Key('record-model-download')),
        );
        await tester.tap(find.byKey(const Key('record-model-download')));
        await tester.pump(const Duration(milliseconds: 150));
        expect(manager.downloads, 2);
        manager.finishDownload();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('record-model-start')), findsOneWidget);
        expect(capture.startTitles, hasLength(1));
        await frame('ready');
        await press('record-model-start');
        expect(capture.startTitles, hasLength(2));
        expect(capture.startedWithCloud, isFalse);
        expect(capture.current.recordingOnly, isFalse);
        expect(
          manager.snapshot.activeRealtimeModelId,
          bilingualRealtimeModelId,
        );
        await tester.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('closing a pending model download cannot start a recording', (
    tester,
  ) async {
    final models = _MissingRealtimeModel();
    addTearDown(models.dispose);
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), capture, localModelManager: models),
    );
    await tester.pumpAndSettle();
    await _startProductCapture(tester);
    await tester.tap(find.byKey(const Key('record-model-download')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(models.hasOperation, isTrue);
    await tester.tap(find.byKey(const Key('record-model-cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('record-model-missing')), findsNothing);
    models.finishDownload();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(capture.startTitles, isEmpty);
    await _startProductCapture(tester);
    expect(capture.startTitles, hasLength(1));
    expect(capture.current.recordingOnly, isFalse);
  });

  for (final width in [390, 320]) {
    testWidgets(
      '$width missing model can use Bailian just once after confirming the target',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width.toDouble(), width == 320 ? 640 : 844);
        t.platformDispatcher.textScaleFactorTestValue = width == 320 ? 1.5 : 1;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final target = BailianConnection(
          bailianEndpoint('ws-review.cn-beijing.maas.aliyuncs.com')!,
          'fixture-only',
          modelId: bailianParaformerModel,
        );
        final settings = BailianSettings()..connection = target;
        final live = BailianRecording(NativePoCBridge(), settings);
        final models = _MissingRealtimeModel();
        final capture = _FakeCaptureGateway();
        final system = _FakeProductSystemGateway();
        addTearDown(models.dispose);
        await t.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(
                initialItems: [
                  _summary(
                    id: 'r1',
                    title: '周五产品访谈',
                    startedAt: DateTime(2026, 11, 27, 10),
                    durationMs: 136000,
                    imageCount: 2,
                    thoughtCount: 1,
                    hasTranscriptionGaps: true,
                    bookmarkCount: 1,
                  ),
                  _summary(
                    id: 'r2',
                    title: '用户访谈 · 第二轮',
                    startedAt: DateTime(2026, 11, 26, 10),
                    durationMs: 1122000,
                    originalAudioName: '访谈.m4a',
                  ),
                ],
              ),
              capture,
              system: system,
              bailian: live,
              localModelManager: models,
              theme: bailianOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await t.pumpAndSettle();
        final once = find.byKey(const Key('record-model-bailian'));
        Future<void> hit(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
        }

        Future<void> frame(String name) async {
          if (bailianOutput != null) {
            await saveAcceptanceFrame(t, bailianOutput, width, name);
          }
        }

        await _startProductCapture(t);
        await t.ensureVisible(once);
        await frame('missing');
        await hit(once);
        expect(find.text(bailianParaformerModel), findsOneWidget);
        expect(find.text('北京 · 业务空间 ws-review'), findsOneWidget);
        await frame('consent');
        await hit(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byTooltip(l10n.close),
          ),
        );
        expect(once, findsOneWidget);
        expect(capture.startTitles, isEmpty);
        expect(system.requestedPermissions, isEmpty);
        await hit(once);
        settings.connection = BailianConnection(target.endpoint, target.key);
        final start = find.widgetWithText(
          FilledButton,
          l10n.recordConfirmCloudStart,
        );
        await hit(start);
        expect(capture.startTitles, isEmpty);
        expect(system.requestedPermissions, isEmpty);
        expect(find.text(l10n.recordBailianTargetChanged), findsOneWidget);
        await t.pump(const Duration(seconds: 6));
        await t.pumpAndSettle();
        settings.connection = target;
        await _startProductCapture(t);
        await hit(once);
        await hit(start);
        expect(capture.startedWithCloud, isTrue);
        expect(capture.current.recordingOnly, isFalse);
        expect(settings.enabled, isFalse);
        expect(models.snapshot.activeRealtimeModelId, bilingualRealtimeModelId);
      },
    );
  }

  testWidgets(
    'one recording can target a saved secondary workspace without changing the default',
    (t) async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      final first = BailianAccount(
        'one',
        '访谈',
        Uri.parse(defaultBailianEndpoint),
        'key-one',
        [const BailianSpeechModel('a', bailianModel, '会议')],
      );
      final second = BailianAccount(
        'two',
        '项目组',
        bailianEndpoint('ws-review.cn-beijing.maas.aliyuncs.com')!,
        'key-two',
        [const BailianSpeechModel('a', bailianParaformerModel, '会议')],
      );
      await settings.storeAccount(first);
      await settings.storeAccount(second);
      final modelManager = _MissingRealtimeModel();
      addTearDown(modelManager.dispose);
      final capture = _FakeCaptureGateway(),
          system = _FakeProductSystemGateway();
      final live = BailianRecording(
        NativePoCBridge(),
        settings,
        connect: (config) async {
          expect(config.matches(second.target(second.models.first)), isTrue);
          throw const SocketException('offline fixture');
        },
      );
      await t.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          capture,
          system: system,
          bailian: live,
          localModelManager: modelManager,
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await _startProductCapture(t);
      final once = find.byKey(const Key('record-model-bailian'));
      final pick = find.byKey(const Key('temporary-two-a'));
      await tap(once);
      await tap(pick);
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.text('项目组')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.text(bailianParaformerModel),
        ),
        findsOneWidget,
      );
      await tap(
        find.descendant(of: dialog, matching: find.byTooltip(l10n.close)),
      );
      expect(capture.startTitles, isEmpty);
      expect(system.requestedPermissions, isEmpty);
      await tap(once);
      await tap(pick);
      await tap(
        find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
      );
      expect(capture.startedWithCloud, isTrue);
      expect(settings.connection!.serviceId, first.id);
      expect(settings.enabled, isFalse);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'missing model opens unconfigured Bailian without starting the microphone',
    (t) async {
      FlutterSecureStorage.setMockInitialValues({});
      final settings = BailianSettings();
      final live = BailianRecording(NativePoCBridge(), settings);
      final models = _MissingRealtimeModel();
      final capture = _FakeCaptureGateway();
      final system = _FakeProductSystemGateway();
      addTearDown(models.dispose);
      await t.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          capture,
          system: system,
          bailian: live,
          localModelManager: models,
        ),
      );
      await t.pumpAndSettle();
      await _startProductCapture(t);
      await t.tap(find.text(l10n.recordSetupBailian));
      await t.pumpAndSettle();
      expect(find.text(l10n.svcSpeechConnection), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byKey(const Key('record-model-missing')), findsOneWidget);
      await t.tap(find.text(l10n.recordSetupBailian));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextFormField).last, 'setup-fixture');
      final save = find.text(l10n.save);
      await t.ensureVisible(save);
      await t.tap(save);
      await t.pumpAndSettle();
      expect(settings.connection!.modelId, bailianModel);
      final once = find.text(l10n.recordModelBailianOnce);
      await t.ensureVisible(once);
      await t.tap(once);
      await t.pumpAndSettle();
      expect(find.text(l10n.confirmBailianRecording), findsOneWidget);
      await t.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byTooltip(l10n.close),
        ),
      );
      await t.pumpAndSettle();
      expect(capture.startTitles, isEmpty);
      expect(system.requestedPermissions, isEmpty);
      expect(settings.enabled, isFalse);
    },
  );

  testWidgets('cloud default requires confirmation for this recording', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final capture = _FakeCaptureGateway();
    final settings = BailianSettings();
    await settings.save(
      useCloud: true,
      updated: BailianConnection(
        Uri.parse(defaultBailianEndpoint),
        'synthetic-key',
      ),
    );
    final live = BailianRecording(NativePoCBridge(), settings);
    final models = _MissingRealtimeModel();
    addTearDown(models.dispose);
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        capture,
        bailian: live,
        localModelManager: models,
      ),
    );
    await tester.pumpAndSettle();
    await _startProductCapture(tester);
    expect(find.text(l10n.confirmBailianRecording), findsOneWidget);
    await tester.tap(find.text(l10n.speechRememberConsent));
    await tester.tap(find.byTooltip(l10n.close));
    await tester.pumpAndSettle();
    expect(capture.startTitles, isEmpty);
    expect(settings.hasRememberedConsent, isFalse);
    await _startProductCapture(tester);
    await tester.tap(find.text(l10n.speechRememberConsent));
    await tester.tap(find.text(l10n.localRecordOption));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('record-model-missing')), findsOneWidget);
    expect(models.checks, 1);
    expect(settings.hasRememberedConsent, isFalse);
    await tester.tap(find.byKey(const Key('record-model-cancel')));
    await tester.pumpAndSettle();
    await _startProductCapture(tester);
    await tester.tap(find.text(l10n.speechRememberConsent));
    await tester.tap(
      find.widgetWithText(FilledButton, l10n.recordConfirmCloudStart),
    );
    await tester.pumpAndSettle();
    expect(capture.startedWithCloud, isTrue);
    expect(models.checks, 1);
    expect(capture.current.recordingOnly, isFalse);
    expect(find.byKey(const Key('product-capture-page')), findsOneWidget);
    expect(settings.hasRememberedConsent, isTrue);
    await tester.pumpWidget(const SizedBox());
    final secondCapture = _FakeCaptureGateway();
    final reloaded = BailianSettings();
    await reloaded.initialize();
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        secondCapture,
        bailian: BailianRecording(NativePoCBridge(), reloaded),
        localModelManager: models,
      ),
    );
    await tester.pumpAndSettle();
    await _startProductCapture(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(secondCapture.startedWithCloud, isTrue);
  });

  for (final width in [390, 320]) {
    testWidgets(
      'opens the third AI citation and restores the answer at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final experience = _FakeSessionExperienceGateway(
          playbackDurationMs: 136000,
          timeline: _interviewTimeline(),
        );
        final repository = _FakeSessionRepository(
          initialItems: [
            _summary(
              id: 'session_2',
              title: '周五产品访谈',
              startedAt: DateTime(2026, 11, 27),
              durationMs: 136000,
            ),
          ],
        );
        final store = _ShellAiDocument();
        final answers = [
          ('这次访谈从哪里开始？', '先回听开头，受访者说「我们先从第一次录音说起」。'),
          ('模型名称哪里让人犹豫？', '受访者说「有人记得服务商，有人只记得自己给它起的名字」。'),
          ('白板照片用来核对什么？', '照片记录了讨论中的草图。受访者说「我们拍下白板，准备回听这段话时再对照当时的草图」。'),
          ('网络中断时最想知道什么？', '先确认声音是否已经保存，再看缺失的文字。'),
          ('下一轮准备怎么做？', '邀请第一次使用的人，从开始录音走到回听。'),
          ('回听时应该先看哪里？', '先看标过重点和留下随想的位置，再听相邻的发言。'),
        ];
        final service = AiServiceProfile(
          id: 'test',
          name: '测试服务',
          apiKind: AiApiKind.openAiCompatible,
          baseUrl: 'https://example.test/v1',
          models: [AiModelProfile(id: 'one', name: '访谈助手', modelId: 'sample')],
        );
        final credentials = _ShellCredentials(
          AiCredentialCatalog(
            services: [AiServiceCredentials(service, 'test-key')],
            defaultChatModelId: 'one',
            defaultChatServiceId: 'test',
          ),
        );
        final services = AiServices(
          credentials: credentials,
          provider: _InterviewAiProvider(answers.map((e) => e.$2).iterator),
          documentStore: (_) => _ShellAiDocument(),
          chatDocumentStore: store,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              repository,
              _FakeCaptureGateway(),
              experience: experience,
              aiServices: services,
              theme: citationOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String key) async {
          await tester.tap(find.byKey(ValueKey(key)));
          await tester.pumpAndSettle();
        }

        await tap('tab-ai');
        await tap('ai-hub-attach');
        await tap('ai-scope-session_2');
        await tap('ai-scope-apply');
        final input = find.byKey(const Key('ai-hub-input'));
        for (final entry in answers) {
          await tester.enterText(input, entry.$1);
          await tester.pump();
          await tap('ai-hub-send');
          expect(find.byKey(const Key('ai-hub-confirm')), findsNothing);
          expect(store.last!.runs.last.text, entry.$2);
        }
        await tester.enterText(input, '回听后继续');
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        final citationKey = ValueKey('ai-citation-${store.last!.runs[2].id}-0');
        final citation = find.byKey(citationKey);
        final list = find.byKey(const Key('ai-hub-messages'));
        final scrollable = find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first;
        await tester.scrollUntilVisible(citation, -120, scrollable: scrollable);
        await Scrollable.ensureVisible(tester.element(citation), alignment: .5);
        await tester.pumpAndSettle();
        final before = tester.getTopLeft(citation).dy;
        final position = tester
            .state<ScrollableState>(scrollable)
            .position
            .pixels;
        expect(position, greaterThan(0));
        if (citationOutput != null) {
          await saveAcceptanceFrame(tester, citationOutput, width, 'chat');
        }
        await tester.tap(citation);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
        final paragraph = find.byKey(
          const ValueKey('product-timeline-speech_18'),
        );
        expect(paragraph.hitTestable(), findsOneWidget);
        expect(find.text(l10n.citedPassage), findsOneWidget);
        expect(experience.current.isPlaying, isFalse);
        expect(find.textContaining('00:18'), findsWidgets);
        if (citationOutput != null) {
          await saveAcceptanceFrame(tester, citationOutput, width, 'source');
        }
        await tap('product-playback-toggle');
        expect(experience.lastPlaybackSample, 18 * 16000);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(citation.hitTestable(), findsOneWidget);
        expect(tester.getTopLeft(citation).dy, closeTo(before, 1));
        expect(
          tester.state<ScrollableState>(scrollable).position.pixels,
          closeTo(position, 1),
        );
        expect(tester.widget<TextField>(input).controller!.text, '回听后继续');
        expect(store.last!.conversations.single.recordIds, ['session_2']);
        expect(store.last!.runs, hasLength(6));
        final focus = FocusManager.instance.primaryFocus?.context;
        expect(focus, isNotNull);
        final focusedKeys = <Key?>[focus!.widget.key];
        focus.visitAncestorElements((el) {
          focusedKeys.add(el.widget.key);
          return true;
        });
        expect(focusedKeys, contains(citationKey));
        if (citationOutput != null) {
          await saveAcceptanceFrame(tester, citationOutput, width, 'return');
          debugPrint(
            'Citation return (${width}px): scroll $position -> ${tester.state<ScrollableState>(scrollable).position.pixels}; button top $before -> ${tester.getTopLeft(citation).dy}',
          );
        }
        experience.timelineItems.removeWhere(
          (item) => item.playbackId == 'speech_18',
        );
        await tester.tap(citation);
        await tester.pumpAndSettle();
        expect(find.text(l10n.citationSourceChanged), findsOneWidget);
        expect(find.text(l10n.citedPassage), findsNothing);
        expect(store.last!.runs[2].text, answers[2].$2);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(citation.hitTestable(), findsOneWidget);
        expect(tester.widget<TextField>(input).controller!.text, '回听后继续');
        expect(tester.getTopLeft(citation).dy, closeTo(before, 1));
        final olderAnswer = find.byKey(ValueKey(store.last!.runs[2].id));
        expect(
          find.descendant(
            of: olderAnswer,
            matching: find.text(l10n.theRecordingTextOrSpeakersHaveChanged423),
          ),
          findsOneWidget,
        );
        if (citationOutput != null) {
          await saveAcceptanceFrame(
            tester,
            citationOutput,
            width,
            'source-updated',
          );
          if (width == 320) {
            final notice = find.descendant(
              of: olderAnswer,
              matching: find.text(
                l10n.theRecordingTextOrSpeakersHaveChanged423,
              ),
            );
            await Scrollable.ensureVisible(
              tester.element(notice),
              alignment: .15,
            );
            await tester.pumpAndSettle();
            await saveAcceptanceFrame(tester, citationOutput, width, 'notice');
          }
        }
        if (width == 390) {
          await tester.tap(citation);
          await tester.pumpAndSettle();
          await _tapDetailMenuAction(
            tester,
            const Key('delete-product-session'),
          );
          await tap('confirm-product-delete');
          expect(repository.deleteCount, 1);
          expect(store.last!.runs[2].text, answers[2].$2);
          expect(
            find.descendant(
              of: citation,
              matching: find.textContaining(l10n.citationRecordingMissing),
            ),
            findsOneWidget,
          );
          expect(
            tester
                .widget<TextButton>(
                  find.descendant(
                    of: citation,
                    matching: find.byType(TextButton),
                  ),
                )
                .onPressed,
            isNull,
          );
          if (citationOutput != null) {
            await saveAcceptanceFrame(tester, citationOutput, width, 'deleted');
          }
        }
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'reopens a saved citation beyond the first fifty imported segments',
    (tester) async {
      const target = 72, step = 48000, start = target * step + 17;
      const words = '请记住这次回听的准确位置。';
      final segments = List.generate(
        80,
        (i) => {
          'startSample': i * step + 17,
          'endSample': (i + 1) * step,
          'text': i == target ? words : '访谈第$i段',
        },
      );
      final experience = _FakeSessionExperienceGateway(
        timeline: [],
        playbackDurationMs: 240000,
        refinementSnapshot: FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.ready,
          document: RefinedFullTextDocument.fromMap({
            'sessionId': 'interview',
            'sourceAudioSamples': 80 * step,
            'sampleRate': 16000,
            'fullText': segments.map((s) => s['text']).join('\n'),
            'composerVersion': refinedTimelineComposerVersion,
            'sourceTimelineFingerprint': sourceTimelineFingerprint([]),
            'segments': segments,
          }),
        ),
      );
      final now = DateTime(2026, 11, 27);
      const id = 'post-$start-$target';
      final citation = AiCitation.fromSegment(
        'interview',
        '导入访谈',
        const AiSourceSegment(segmentId: id, startSample: start, text: words),
      );
      final run = AiRun(
        id: 'answer',
        kind: AiRunKind.chat,
        status: AiRunStatus.complete,
        question: '最后约定了什么？',
        text: '原文是「$words」',
        sourceFingerprint: 'version',
        textLayer: '录后转写',
        hasGaps: false,
        model: 'sample',
        endpoint: 'https://example.test/v1',
        createdAt: now,
        conversationId: 'saved',
        citations: [citation],
      );
      final saved = AiDocument(
        aiChatWorkspaceId,
        [run],
        conversations: [
          AiConversation(
            id: 'saved',
            title: '访谈回听',
            createdAt: now,
            updatedAt: now,
            records: {'interview': '导入访谈'},
          ),
        ],
      );
      final store = _ShellAiDocument()
        ..last = AiDocument.fromMap(saved.toMap(), aiChatWorkspaceId);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(
            initialItems: [
              _summary(
                id: 'interview',
                title: '导入访谈',
                startedAt: now,
                durationMs: 240000,
              ),
            ],
          ),
          _FakeCaptureGateway(),
          experience: experience,
          aiServices: AiServices(
            credentials: _ShellCredentials(),
            provider: _UnusedProvider(),
            documentStore: (_) => _ShellAiDocument(),
            chatDocumentStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final key in [
        'tab-ai',
        'ai-hub-history',
        'ai-history-saved',
        'ai-citation-answer-0',
      ]) {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }
      expect(find.text(l10n.citedPassage), findsOneWidget);
      final card = find.byKey(const ValueKey('product-timeline-$id'));
      expect(card.hitTestable(), findsOneWidget);
      expect(experience.current.isPlaying, isFalse);
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      expect(experience.lastPlaybackSample, start);
      expect(experience.current.isPlaying, isTrue);
      final row = find.ancestor(
        of: card,
        matching: find.byType(ProductTimelineRow),
      );
      expect(tester.widget<ProductTimelineRow>(row).selected, isTrue);
      experience.emitPlaybackPosition(79 * step + 100);
      await tester.pumpAndSettle();
      final selected = tester
          .widgetList<ProductTimelineRow>(find.byType(ProductTimelineRow))
          .where((row) => row.selected);
      // The reader groups adjacent transcript windows into a single turn.
      expect(selected.single.displayText, contains('访谈第79段'));

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'detail chat preserves search, scope and the ordinary tab draft',
    (tester) async {
      final store = _ShellAiDocument();
      final services = AiServices(
        credentials: _ShellCredentials(),
        provider: _UnusedProvider(),
        documentStore: (_) => _ShellAiDocument(),
        chatDocumentStore: store,
      );
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          aiServices: services,
        ),
      );
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('ai-hub-input'));
      final aiTab = find.byKey(const Key('tab-ai'));
      await tester.tap(aiTab);
      await tester.pumpAndSettle();
      await tester.enterText(input, '普通对话的草稿');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text('首页').last);
      await tester.pumpAndSettle();
      final search = find.byKey(const Key('records-search-field'));
      await tester.enterText(search, '现场访谈');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search-session-session_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-session-ai')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai-attached-session_2')), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      await tester.enterText(input, '针对这次访谈');
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        store.last!.conversations
            .singleWhere((c) => c.draft == '针对这次访谈')
            .records
            .keys,
        ['session_2'],
      );
      await tester.tap(find.byTooltip(l10n.aiHubBackToRecording));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, '现场访谈');
      await tester.tap(aiTab);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, '普通对话的草稿');
      expect(find.byTooltip(l10n.aiHubAttach), findsOneWidget);
      expect(
        store.last!.conversations
            .singleWhere((c) => c.draft == '普通对话的草稿')
            .records,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'home shares only confirmed text and opens AI with the same selection',
    (tester) async {
      final transfer = _FakeTransferGateway();
      final repository = _FakeSessionRepository();
      await tester.pumpWidget(
        _testApp(repository, _FakeCaptureGateway(), transfer: transfer),
      );
      await tester.pumpAndSettle();
      await tester.longPress(
        find.byKey(const ValueKey('product-session-session_2')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.homeSelectRecords));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.homeShare));
      await tester.pumpAndSettle();
      expect(transfer.sharedPlainText, isEmpty);
      await tester.tap(find.byKey(const Key('home-confirm-share')));
      await tester.pumpAndSettle();
      expect(transfer.sharedPlainText.single, startsWith('现场访谈'));
      expect(transfer.sharedSessionIds, ['session_2']);
      expect(transfer.sharedPlainText.single, isNot(contains('课程笔记')));
      await tester.tap(find.text(l10n.homeAskAi));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai-hub-input')), findsOneWidget);
      expect(find.byKey(const Key('ai-attached-session_2')), findsOneWidget);
      expect(find.text('现场访谈'), findsOneWidget);
      await tester.tap(find.byKey(const Key('ai-hub-new')));
      await tester.pumpAndSettle();
      expect(find.byTooltip(l10n.aiHubAttach), findsOneWidget);
      expect(find.text('现场访谈'), findsNothing);
    },
  );

  testWidgets('renders product home and real session list', (tester) async {
    final repository = _FakeSessionRepository();
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(_testApp(repository, capture));
    await tester.pumpAndSettle();

    expect(find.text('MomentAI'), findsOneWidget);
    expect(find.byKey(const Key('home-record')).hitTestable(), findsOneWidget);
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const Key('product-primary-action')),
          )
          .tooltip,
      l10n.startRecording,
    );
    expect(find.text('现场访谈'), findsWidgets);

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    final records = find.byKey(const PageStorageKey('product-home'));
    expect(
      find.descendant(of: records, matching: find.text('现场访谈')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: records, matching: find.text('课程笔记')),
      findsOneWidget,
    );
    expect(repository.listCount, greaterThanOrEqualTo(1));
  });

  for (final initialPermission in [
    ProductPermissionStatus.notDetermined,
    ProductPermissionStatus.notGranted,
  ]) {
    testWidgets(
      'home waits for $initialPermission authorization before starting',
      (tester) async {
        final completion = Completer<void>();
        final system = _FakeProductSystemGateway(
          microphonePermission: initialPermission,
        )..requestCompletion = completion.future;
        final capture = _FakeCaptureGateway();
        await tester.pumpWidget(
          _testApp(_FakeSessionRepository(), capture, system: system),
        );
        await tester.pumpAndSettle();
        expect(system.requestedPermissions, isEmpty);
        await tester.tap(find.byKey(const Key('product-primary-action')));
        await tester.pump();
        expect(system.requestedPermissions, [ProductPermission.microphone]);
        expect(capture.startTitles, isEmpty);
        expect(
          tester
              .widget<FloatingActionButton>(
                find.byKey(const Key('product-primary-action')),
              )
              .onPressed,
          isNull,
        );
        expect(find.byKey(const Key('product-capture-page')), findsNothing);
        completion.complete();
        await tester.pumpAndSettle();
        expect(capture.startTitles, hasLength(1));
        expect(capture.current.state, 'recording');
        expect(system.requestedPermissions, [ProductPermission.microphone]);
      },
    );
  }

  testWidgets(
    'home denial does not record and a later authorized retry starts',
    (tester) async {
      final system = _FakeProductSystemGateway(
        microphonePermission: ProductPermissionStatus.notGranted,
      )..requestOutcome = ProductPermissionStatus.notGranted;
      final capture = _FakeCaptureGateway();
      await tester.pumpWidget(
        _testApp(_FakeSessionRepository(), capture, system: system),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-primary-action')));
      await tester.pumpAndSettle();
      expect(capture.startTitles, isEmpty);
      expect(find.text('未获得麦克风权限，你可以再次点击授权。'), findsOneWidget);
      system.requestOutcome = ProductPermissionStatus.authorized;
      await tester.tap(find.byKey(const Key('product-primary-action')));
      await tester.pumpAndSettle();
      expect(capture.startTitles, hasLength(1));
      expect(system.requestedPermissions, [
        ProductPermission.microphone,
        ProductPermission.microphone,
      ]);
    },
  );

  testWidgets(
    'home identifies unavailable microphone input after permission is granted',
    (tester) async {
      final capture = _FakeCaptureGateway()
        ..startError = PlatformException(
          code: 'RecordingRuntimeError',
          details: 'audio_input_unavailable',
        );
      await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await _startProductCapture(tester);
      expect(find.text(l10n.recordAudioInputUnavailable), findsOneWidget);
      expect(find.text(l10n.someLocalDataCouldNotBeRead), findsNothing);
      expect(find.byKey(const Key('product-capture-duration')), findsNothing);
    },
  );

  testWidgets('granting microphone on retry clears the previous denial', (
    tester,
  ) async {
    final system = _FakeProductSystemGateway(
      microphonePermission: ProductPermissionStatus.notDetermined,
    )..requestOutcome = ProductPermissionStatus.notGranted;
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), capture, system: system),
    );
    await tester.pumpAndSettle();
    final record = find.byKey(const Key('product-primary-action'));
    await tester.tap(record);
    await tester.pumpAndSettle();
    expect(find.text(l10n.viewPermissions), findsOneWidget);
    expect(capture.startTitles, isEmpty);

    system.requestOutcome = ProductPermissionStatus.authorized;
    await tester.tap(record);
    await tester.pumpAndSettle();
    expect(capture.startTitles, hasLength(1));
    expect(find.byKey(const Key('product-capture-duration')), findsOneWidget);
    expect(find.text(l10n.viewPermissions), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets(
    'home rechecks a revoked grant and does not misreport unavailable capture as denial',
    (tester) async {
      final system = _FakeProductSystemGateway();
      final capture = _FakeCaptureGateway()
        ..startError = UnsupportedError('no native recorder');
      await tester.pumpWidget(
        _testApp(_FakeSessionRepository(), capture, system: system),
      );
      await tester.pumpAndSettle();
      system.microphonePermission = ProductPermissionStatus.denied;
      await tester.tap(find.byKey(const Key('product-primary-action')));
      await tester.pumpAndSettle();
      expect(capture.startTitles, isEmpty);
      expect(system.requestedPermissions, isEmpty);
      expect(find.text('麦克风未授权，请在系统设置中开启。'), findsOneWidget);
      system.microphonePermission = ProductPermissionStatus.authorized;
      await tester.tap(find.byKey(const Key('product-primary-action')));
      await tester.pumpAndSettle();
      expect(find.text('当前版本尚未接入此设备的录音功能。'), findsOneWidget);
      expect(find.text('查看权限'), findsNothing);
      expect(capture.startTitles, hasLength(1));
    },
  );

  test(
    'camera permission uses the same gate and cannot start camera after denial',
    () async {
      final system = _FakeProductSystemGateway(
        cameraPermission: ProductPermissionStatus.notDetermined,
      )..requestOutcome = ProductPermissionStatus.denied;
      final capture = _FakeCaptureGateway();
      final coordinator = AppCoordinator(
        captureGateway: capture,
        sessionRepository: _FakeSessionRepository(),
        systemGateway: system,
      );
      addTearDown(coordinator.dispose);
      await coordinator.startRecording('test');
      await expectLater(
        coordinator.openCamera(),
        throwsA(isA<ProductPermissionException>()),
      );
      expect(system.requestedPermissions, [ProductPermission.camera]);
      expect(capture.cameraCount, 0);
      expect(capture.current.state, 'recording');
    },
  );

  testWidgets('home permission read failure never starts recording', (
    tester,
  ) async {
    final system = _FakeProductSystemGateway();
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), capture, system: system),
    );
    await tester.pumpAndSettle();
    system.overviewError = StateError('read failed');
    await tester.tap(find.byKey(const Key('product-primary-action')));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法读取麦克风权限，请重试。'), findsOneWidget);
    expect(capture.startTitles, isEmpty);
    expect(system.requestedPermissions, isEmpty);
  });

  testWidgets('saved pause events display without a text payload', (
    tester,
  ) async {
    final event = TimelineItem.fromMap({
      'kind': 'event',
      'type': 'user_pause_began',
      'sequence': 2,
      'sampleOffset': 192000,
    });
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: _FakeSessionExperienceGateway(timeline: [event]),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('product-session-session_2')));
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey('product-timeline-${event.playbackId}'));
    expect(
      find.descendant(
        of: row,
        matching: find.text(l10n.microphoneStoppedAudioPositionIsUnchanged),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('00:00:12')),
      findsOneWidget,
    );
  });

  testWidgets(
    'a note made while paused plays at its original recording position',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final capture = _FakeCaptureGateway();
      final experience = _FakeSessionExperienceGateway(
        timeline: capture.timelineItems,
      );
      await tester.pumpWidget(
        _testApp(_FakeSessionRepository(), capture, experience: experience),
      );
      await tester.pumpAndSettle();

      Future<void> press(String key) async {
        final target = find.byKey(Key(key));
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await press('home-record');
      await press('toggle-product-recording-pause');
      final anchor = capture.current.committedMs * 16;
      expect(anchor, greaterThan(0));
      await press('product-capture-thought');
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('product-thought-input')),
        '回听这段访谈',
      );
      await tester.pump();
      await press('save-product-thought');
      expect(find.byType(AlertDialog), findsNothing);
      expect(capture.current.state, 'paused');
      final note = capture.timelineItems.singleWhere((item) => item.isThought);
      expect(note.sampleOffset, anchor);
      await press('toggle-product-recording-pause');
      expect(capture.current.state, 'recording');
      await press('end-product-recording');
      await press('confirm-end-product-recording');
      expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
      await press('product-timeline-${note.playbackId}');
      expect(experience.lastAnchorId, note.playbackId);
      expect(experience.lastPlaybackSample, anchor);
    },
  );

  testWidgets('starts and safely ends from the product flow', (tester) async {
    final repository = _FakeSessionRepository();
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(_testApp(repository, capture));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('product-primary-action')));
    await tester.pumpAndSettle();

    expect(find.text('开始一条记录'), findsNothing);
    expect(capture.startTitles, hasLength(1));
    expect(capture.startTitles.single, endsWith(' 的记录'));
    expect(find.byKey(const Key('product-capture-duration')), findsOneWidget);
    expect(find.text('已安全保存到'), findsNothing);

    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pumpAndSettle();

    expect(capture.stopCount, 1);
    expect(find.byKey(const Key('product-capture-complete')), findsNothing);
    expect(find.byKey(const Key('finish-product-capture')), findsNothing);
    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(find.text('产品化录音'), findsWidgets);
    expect(find.byKey(const Key('capture-saved-confirmation')), findsOneWidget);
    expect(repository.getSessionCount, 1);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-primary-action')), findsOneWidget);
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const Key('product-primary-action')),
          )
          .tooltip,
      l10n.startRecording,
    );
  });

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
        final experience = _FakeSessionExperienceGateway(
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
            child: _testApp(
              _FakeSessionRepository(
                initialItems: [
                  _summary(
                    id: 'session_2',
                    title: '周五产品访谈',
                    startedAt: DateTime(2026, 11, 27),
                    durationMs: 136000,
                  ),
                ],
              ),
              _FakeCaptureGateway(),
              experience: experience,
              theme: archiveSearchOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final field = find.byKey(const Key('records-search-field'));
        await tester.enterText(field, '配置');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        final second = content.lastIndexOf('配置');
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
        _expectFullTextMatchVisible(tester, '配置', 1);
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
        expect(tester.widget<TextField>(field).controller!.text, '配置');
        expect(hit, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'local search opens late timeline hits and plays their exact samples',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final timeline = List.generate(
        65,
        (index) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'search_segment_$index',
          'sampleOffset': index * 16000 + 53,
          'endSample': (index + 1) * 16000 + 53,
          'text': index == 61
              ? '目标 目标'
              : index == 62
              ? '目标'
              : '普通第 $index 段',
        }),
      );
      final experience = _FakeSessionExperienceGateway(timeline: timeline);
      final repository = _FakeSessionRepository(
        initialItems: [
          _summary(
            id: 'session_2',
            title: '搜索访谈',
            startedAt: DateTime(2026, 8, 30),
            durationMs: 65000,
          ),
        ],
      );
      await tester.pumpWidget(
        _testApp(repository, _FakeCaptureGateway(), experience: experience),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('首页').last);
      await tester.pumpAndSettle();
      final field = find.byKey(const Key('records-search-field'));
      await tester.enterText(field, '访谈');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('search-session-session_2')),
        findsOneWidget,
      );
      await tester.enterText(field, '目标');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final firstHit = find.byKey(
        const ValueKey('search-hit-session_2-search_segment_61:0'),
      );
      await tester.ensureVisible(firstHit);
      await tester.tap(firstHit);
      await tester.pumpAndSettle();
      expect(find.text('1/3'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('product-timeline-search_segment_61')),
        findsOneWidget,
      );
      expect(experience.lastPlaybackSample, -1);
      await tester.tap(find.byKey(const Key('detail-search-next')));
      await tester.pumpAndSettle();
      expect(find.text('2/3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-search-next')));
      await tester.pumpAndSettle();
      expect(find.text('3/3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-search-play')));
      await tester.pumpAndSettle();
      expect(experience.lastPlaybackSample, 62 * 16000 + 53);
      expect(experience.lastAnchorId, 'search_segment_62');
      await tester.tap(find.byKey(const Key('detail-search-previous')));
      await tester.pumpAndSettle();
      experience.emitPlaybackPosition(64 * 16000 + 53);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail-return-to-playback')),
        findsOneWidget,
      );
      expect(find.text('2/3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-return-to-playback')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('product-timeline-search_segment_64')),
        findsOneWidget,
      );
      await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
      expect(find.byKey(const Key('detail-search-field')), findsNothing);
    },
  );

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
      final experience = _FakeSessionExperienceGateway(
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
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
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
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));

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
    await tester.enterText(searchField, '不存在的关键词');
    await tester.pumpAndSettle();
    expect(tester.getRect(detail).bottom, closeTo(body.bottom, 1));
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(tester.getRect(detail).bottom, closeTo(body.bottom, 1));
    await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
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
      final experience = _FakeSessionExperienceGateway();
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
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
        final experience = _FakeSessionExperienceGateway(timeline: timeline);
        if (withSpeakers) {
          experience.speakerSnapshot = SpeakerDiarizationSnapshot(
            status: SpeakerDiarizationStatus.ready,
            document: experience._speakerDocument(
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
          _testApp(
            _FakeSessionRepository(),
            _FakeCaptureGateway(),
            experience: experience,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pumpAndSettle();
        await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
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
        final experience = _FakeSessionExperienceGateway(timeline: timeline);
        if (withSpeakers) {
          experience.speakerSnapshot = SpeakerDiarizationSnapshot(
            status: SpeakerDiarizationStatus.ready,
            document: experience._speakerDocument(
              sessionId: 'session_2',
              requestedSpeakerCount: 2,
            ),
          );
        }
        await tester.pumpWidget(
          _testApp(
            _FakeSessionRepository(),
            _FakeCaptureGateway(),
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
        await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
        final field = find.byKey(const Key('detail-search-field'));
        expect(tester.widget<TextField>(field).decoration!.labelText, '搜索全文');
        await tester.enterText(field, '目标');
        await tester.pumpAndSettle();
        expect(find.text('1/2'), findsOneWidget);
        _expectFullTextMatchVisible(tester, '目标', 0);
        expect(experience.lastPlaybackSample, -1);
        await tester.tap(find.byKey(const Key('detail-search-next')));
        await tester.pumpAndSettle();
        expect(find.text('2/2'), findsOneWidget);
        _expectFullTextMatchVisible(tester, '目标', 1);
        await tester.tap(find.byKey(const Key('detail-search-play')));
        await tester.pumpAndSettle();
        expect(experience.lastPlaybackSample, 61 * 16000 + 53);
        expect(experience.lastAnchorId, 'full_segment_61');
        expect(tester.widget<TextField>(field).decoration!.labelText, '搜索全文');
        await tester.tap(find.byKey(const Key('detail-search-previous')));
        await tester.pumpAndSettle();
        _expectFullTextMatchVisible(tester, '目标', 0);
        await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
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
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: _FakeSessionExperienceGateway(
            timeline: _fullTextSearchTimeline(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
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
      final experience = _FakeSessionExperienceGateway(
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
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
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
    final experience = _FakeSessionExperienceGateway(
      timeline: timeline,
      refinementFuture: completion.future,
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
    await tester.enterText(find.byKey(const Key('detail-search-field')), '关键词');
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
    _expectFullTextMatchVisible(tester, '关键词', 1);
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
    final experience = _FakeSessionExperienceGateway(
      timeline: timeline,
      refinementFuture: completion.future,
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('detail-search-toggle'));
    await tester.enterText(find.byKey(const Key('detail-search-field')), '关键词');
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

  testWidgets('stale list search hits are revalidated before navigation', (
    tester,
  ) async {
    final timeline = [
      TimelineItem.fromMap({
        'kind': 'transcript',
        'segmentId': 'stale',
        'sampleOffset': 16053,
        'endSample': 32000,
        'text': '旧关键词',
      }),
    ];
    final experience = _FakeSessionExperienceGateway(timeline: timeline);
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('records-search-field')),
      '旧关键词',
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    timeline[0] = TimelineItem.fromMap({
      'kind': 'transcript',
      'segmentId': 'stale',
      'sampleOffset': 16053,
      'endSample': 32000,
      'text': '更新后的文字',
    });
    await tester.tap(
      find.byKey(const ValueKey('search-hit-session_2-stale:0')),
    );
    await tester.pumpAndSettle();
    expect(find.text('未找到匹配项'), findsOneWidget);
    expect(find.text('文字已更新或无法读取，请重新选择搜索结果。'), findsOneWidget);
    expect(experience.lastPlaybackSample, -1);
    expect(
      tester
          .widget<TextButton>(find.byKey(const Key('detail-search-play')))
          .onPressed,
      isNull,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配内容，请尝试其他关键词。'), findsOneWidget);
  });

  testWidgets(
    'newly saved recording asks once, uses current summary default and shows its overview on home',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      const insets = FakeViewPadding(top: 62, bottom: 34);
      tester.view.padding = insets;
      tester.view.viewPadding = insets;
      addTearDown(tester.view.reset);
      final prefs = _MemoryPostAi();
      final store = _ShellAiDocument();
      const reply =
          '## 录音标题\n春季包装评审\n## 一句话结论\n保留米白底色。\n## 简短概览\n讨论了茶叶包装。\n## 关键要点\n- 印刷样张\n## 主要结论\n- 保留底色';
      final provider = _InterviewAiProvider([reply, reply].iterator);
      final credentials = _ShellCredentials(_postRecordingCatalog('first'));
      final recordedAt = DateTime.now();
      Future<void> record(String title, {bool defer = false}) async {
        final repo = _FakeSessionRepository(
          initialItems: [
            _summary(
              id: 'session_active',
              title: title,
              startedAt: recordedAt,
              durationMs: 2000,
            ),
          ],
        );
        final app = _testApp(
          repo,
          _FakeCaptureGateway(),
          postRecordingAiPreference: prefs,
          theme: styleOutput == null
              ? null
              : acceptanceTheme(
                  buildProductTheme().copyWith(platform: TargetPlatform.iOS),
                ),
          experience: _FakeSessionExperienceGateway(
            timeline: _interviewTimeline(),
          ),
          aiServices: AiServices(
            credentials: credentials,
            provider: provider,
            documentStore: (_) => store,
          ),
        );
        await tester.pumpWidget(
          RepaintBoundary(key: acceptanceRenderBoundary, child: app),
        );
        await tester.pumpAndSettle();
        await _startProductCapture(tester);
        await tester.tap(find.byKey(const Key('end-product-recording')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm-end-product-recording')),
        );
        await tester.pumpAndSettle();
        if (!prefs.automatic) {
          expect(provider.lastPayload, isEmpty);
          if (defer) {
            if (styleOutput != null) {
              await saveAcceptanceFrame(
                tester,
                styleOutput,
                402,
                'post-save-prompt',
              );
            }
            await tester.tap(find.byKey(const Key('post-ai-always')));
            await tester.pumpAndSettle();
            await tester.tap(find.text(l10n.postAiLater));
            await tester.pumpAndSettle();
            expect(prefs.automatic, isFalse);
            expect(store.last, isNull);
            expect(provider.lastPayload, isEmpty);
            await tester.pumpWidget(const SizedBox());
            await tester.pumpAndSettle();
            return;
          }
          await tester.tap(find.byKey(const Key('post-ai-always')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('post-ai-generate')));
          await tester.pumpAndSettle();
        }
        expect(find.byKey(const Key('post-ai-generate')), findsNothing);
        expect(store.last!.runs.single.status, AiRunStatus.complete);
        expect(
          store.last!.runs.single.serviceId,
          credentials.catalog!.defaultSummaryServiceId,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.text('讨论了茶叶包装。'),
          findsOneWidget,
          reason: '返回首页后应显示 $title 的简介',
        );
        expect(find.text(title == '自定标题' ? title : '春季包装评审'), findsOneWidget);
        final date = find.byKey(const Key('home-group-session_active'));
        final overview = find.text('讨论了茶叶包装。');
        expect(
          tester.getRect(date).bottom,
          lessThanOrEqualTo(tester.getRect(overview).top),
        );
        if (styleOutput != null && title != '自定标题') {
          await saveAcceptanceFrame(
            tester,
            styleOutput,
            402,
            'home-with-overview',
          );
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      }

      await record('这次稍后整理', defer: true);
      await record(defaultSessionTitle(recordedAt));
      expect(prefs.automatic, isTrue);
      store.last = null;
      credentials.catalog = _postRecordingCatalog('second');
      await record('自定标题');
    },
  );

  for (final reopen in [false, true]) {
    testWidgets(
      'approved post-recording AI survives leaving detail (reopen: $reopen)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(402, 874);
        addTearDown(tester.view.reset);
        final recordedAt = DateTime.now();
        final title = defaultSessionTitle(recordedAt);
        final repo = _FakeSessionRepository(
          initialItems: [
            _summary(
              id: 'session_active',
              title: title,
              startedAt: recordedAt,
              durationMs: 2000,
            ),
          ],
        );
        const reply =
            '## 录音标题\n春季包装评审\n## 一句话结论\n保留米白底色。\n## 简短概览\n讨论了茶叶包装。\n## 关键要点\n- 印刷样张\n## 主要结论\n- 保留底色';
        final gate = Completer<void>();
        final provider = _InterviewAiProvider([reply].iterator, gate: gate);
        final store = _ShellAiDocument();
        await tester.pumpWidget(
          _testApp(
            repo,
            _FakeCaptureGateway(),
            postRecordingAiPreference: _MemoryPostAi(),
            experience: _FakeSessionExperienceGateway(
              timeline: _interviewTimeline(),
            ),
            aiServices: AiServices(
              credentials: _ShellCredentials(_postRecordingCatalog('first')),
              provider: provider,
              documentStore: (_) => store,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _startProductCapture(tester);
        await tester.tap(find.byKey(const Key('end-product-recording')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm-end-product-recording')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('post-ai-generate')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(provider.lastPayload, isNotEmpty);
        expect(store.last!.runs.single.status, AiRunStatus.running);
        final runId = store.last!.runs.single.id;
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('product-session-detail')), findsNothing);
        if (reopen) {
          await repo.renameSession('session_active', '我的访谈笔记');
          await tester.tap(
            find.byKey(const ValueKey('home-row-session_active')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump();
          expect(
            find.byKey(const Key('session-ai-summary-pane')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('ai-stop')), findsOneWidget);
          expect(find.byKey(const Key('post-ai-generate')), findsNothing);
        }
        gate.complete();
        await tester.pumpAndSettle();
        expect(store.last!.runs.single.id, runId);
        expect(store.last!.runs.single.status, AiRunStatus.complete);
        if (reopen) {
          expect(find.byKey(const Key('ai-stop')), findsNothing);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(find.text(reopen ? '我的访谈笔记' : '春季包装评审'), findsOneWidget);
        expect(find.text('讨论了茶叶包装。'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'remembering future recording consent still checks the target shown today',
    (tester) async {
      final prefs = _MemoryPostAi();
      final credentials = _ShellCredentials(_postRecordingCatalog('first'));
      final provider = _InterviewAiProvider(const <String>[].iterator);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          postRecordingAiPreference: prefs,
          experience: _FakeSessionExperienceGateway(
            timeline: _interviewTimeline(),
          ),
          aiServices: AiServices(
            credentials: credentials,
            provider: provider,
            documentStore: (_) => _ShellAiDocument(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _startProductCapture(tester);
      await tester.tap(find.byKey(const Key('end-product-recording')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('post-ai-always')));
      await tester.pumpAndSettle();
      credentials.catalog = _postRecordingCatalog('changed');
      await tester.tap(find.byKey(const Key('post-ai-generate')));
      await tester.pumpAndSettle();
      expect(prefs.automatic, isFalse);
      expect(provider.lastPayload, isEmpty);
      expect(find.text(l10n.summaryReviewChanged), findsOneWidget);
    },
  );

  testWidgets('terminal updates navigate only once while details are loading', (
    tester,
  ) async {
    final gate = Completer<void>();
    final repository = _FakeSessionRepository(getSessionGate: gate);
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(_testApp(repository, capture));
    await tester.pumpAndSettle();

    await _startProductCapture(tester);
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(repository.getSessionCount, 1);
    expect(find.text('录音已保存，正在打开详情…'), findsOneWidget);

    capture.emit(capture.current);
    capture.emit(capture.current);
    await tester.pump();
    expect(repository.getSessionCount, 1);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(repository.getSessionCount, 1);
  });

  testWidgets('a transient detail read failure stays recoverable', (
    tester,
  ) async {
    final repository = _FakeSessionRepository(getSessionFailuresRemaining: 1);
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(_testApp(repository, capture));
    await tester.pumpAndSettle();

    await _startProductCapture(tester);
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('录音已保存。请从首页重新打开。'), findsOneWidget);
    expect(find.byKey(const Key('retry-open-capture-details')), findsOneWidget);
    expect(repository.getSessionCount, 1);

    await tester.tap(find.byKey(const Key('retry-open-capture-details')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(repository.getSessionCount, 2);
  });

  testWidgets('completed with gaps opens details with a persistent warning', (
    tester,
  ) async {
    final repository = _FakeSessionRepository(
      activeSessionStatus: SessionStatus.completedWithGaps,
    );
    final capture = _FakeCaptureGateway(stopState: 'completed_with_gaps');
    await tester.pumpWidget(_testApp(repository, capture));
    await tester.pumpAndSettle();

    await _startProductCapture(tester);
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(find.text('已保存可恢复的部分。'), findsOneWidget);
    expect(find.text('部分内容缺失。时间线和回听仅提供已确认完整的片段。'), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    expect(find.text('部分内容缺失。时间线和回听仅提供已确认完整的片段。'), findsOneWidget);
  });

  for (final language in ['zh', 'en']) {
    testWidgets(
      'one stable processing notice across stages and tabs ($language)',
      (tester) async {
        setApplicationLanguage(language);
        addTearDown(() => setApplicationLanguage('zh'));
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        tester.platformDispatcher.textScaleFactorTestValue = 1.8;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final experience = _FakeSessionExperienceGateway(
          transcriptionFinishing: true,
        );
        await tester.pumpWidget(
          _testApp(
            _FakeSessionRepository(),
            _FakeCaptureGateway(),
            experience: experience,
          ),
        );
        await tester.pumpAndSettle();
        // Enter from the saved-record list, without the just-recorded hint.
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('product-session-session_2')),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        final notice = find.byKey(const Key('transcript-processing-banner'));
        expect(notice, findsOneWidget);
        expect(
          find.text(l10n.transcriptProcessingTranscribing),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('timeline-text-layer-status')),
          findsNothing,
        );
        final size = tester.getSize(notice);
        for (final phase in [
          TranscriptionPhase.waitingForRefinement,
          TranscriptionPhase.refining,
        ]) {
          experience.phaseOverride = phase;
          await tester.pump(const Duration(seconds: 2));
          await tester.pump();
          expect(tester.getSize(notice), size);
          expect(
            find.text(
              phase == TranscriptionPhase.refining
                  ? l10n.transcriptProcessingRefining
                  : l10n.transcriptProcessingWaiting,
            ),
            findsOneWidget,
          );
        }
        await tester.ensureVisible(
          find.byKey(const Key('detail-fulltext-tab')),
        );
        await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
        await tester.pump();
        expect(notice, findsOneWidget);
        expect(
          find.byKey(const Key('full-text-refining-banner')),
          findsNothing,
        );
        expect(find.text(l10n.transcriptProcessingRefining), findsOneWidget);
        experience.phaseOverride = TranscriptionPhase.idle;
        experience.transcriptionFinishing = false;
        experience.refinementSnapshot = const FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.failed,
        );
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.text(l10n.transcriptProcessingFailed), findsOneWidget);
        expect(
          find.byKey(const Key('full-text-refinement-failed')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: notice,
            matching: find.byType(CircularProgressIndicator),
          ),
          findsNothing,
        );
        expect(tester.getSize(notice), size);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('direct details show live text while SenseVoice finishes', (
    tester,
  ) async {
    final refinement = Completer<FullTextRefinementSnapshot>();
    final timeline = _FakeSessionExperienceGateway().timelineItems;
    final sources = refinementTimelineSources(timeline);
    final experience = _FakeSessionExperienceGateway(
      timeline: timeline,
      refinementFuture: refinement.future,
      transcriptionFinishing: true,
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();

    await _startProductCapture(tester);
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(find.text('正在转写，已有内容可先查看'), findsOneWidget);
    final detailList = find.descendant(
      of: find.byKey(const Key('product-session-detail')),
      matching: find.byType(ListView),
    );
    final liveText = find.text('这是一条产品转写。');
    await tester.ensureVisible(liveText);
    expect(liveText.hitTestable(), findsOneWidget);

    experience.transcriptionFinishing = false;
    refinement.complete(
      FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument(
          sessionId: 'session_active',
          modelId: senseVoiceFullTextModelId,
          fullText: '这是一条停止后自动完成的精修文字。',
          sourceAudioSamples: 2_000_000,
          sampleRate: 16000,
          createdAt: DateTime.utc(2026, 8, 30),
          segments: const [],
          initializationMs: 1,
          decodeMs: 10,
          realTimeFactor: 0.1,
          peakRssBytes: 1,
          sourceTimelineFingerprint: sourceTimelineFingerprint(sources),
          composerVersion: refinedTimelineComposerVersion,
          timelineProjection: const [
            RefinedTimelineSegment(
              segmentId: 'seg_product_1',
              startSample: 16000,
              endSample: 32000,
              refinedText: '这是一条停止后自动完成的精修文字。',
              fallback: false,
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    await tester.drag(detailList, const Offset(0, 1000));
    await tester.pumpAndSettle();
    expect(find.text('正在转写，已有内容可先查看'), findsNothing);
  });

  testWidgets(
    'other-session speaker completion enables analysis without navigation',
    (tester) async {
      final activity = ValueNotifier(true);
      addTearDown(activity.dispose);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          backgroundModelWorkActivity: activity,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
      final analyze = find.byKey(const Key('analyze-speakers'));
      expect(tester.widget<OutlinedButton>(analyze).onPressed, isNull);
      activity.value = false;
      await tester.pumpAndSettle();
      expect(tester.widget<OutlinedButton>(analyze).onPressed, isNotNull);
      activity.value = true;
      await tester.pumpAndSettle();
      expect(tester.widget<OutlinedButton>(analyze).onPressed, isNull);
    },
  );

  testWidgets(
    'failed speaker rebuild keeps the old badges and exposes a retry',
    (tester) async {
      final pending = Completer<SpeakerDiarizationDocument>();
      final experience = _FakeSessionExperienceGateway(
        speakerAnalysisFuture: pending.future,
      );
      final previous = experience._speakerDocument(
        sessionId: 'session_2',
        requestedSpeakerCount: 2,
      );
      experience.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: previous,
      );
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
      await tester.tap(find.byKey(const Key('correct-speaker-count')));
      await tester.pumpAndSettle();
      final confirm = find.byKey(const Key('confirm-speaker-analysis'));
      await tester.ensureVisible(confirm);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(experience.lastForceRebuild, isTrue);
      expect(experience.speakerDeletionCount, 0);
      expect(find.text('说话人分析 · 2 人'), findsOneWidget);
      pending.completeError(StateError('model unavailable'));
      await tester.pumpAndSettle();
      expect(find.text('说话人分析 · 2 人'), findsOneWidget);
      expect(find.byKey(const Key('speaker-rebuild-error')), findsOneWidget);
      expect(find.textContaining('model unavailable'), findsNothing);
      expect(find.textContaining(l10n.speakerAnalysisFailed), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('correct-speaker-count')))
            .onPressed,
        isNotNull,
      );
    },
  );

  for (final width in [390, 320]) {
    testWidgets(
      'speaker review preserves the reader and transport at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final items = [
          TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 'opening',
            'sampleOffset': 16000,
            'endSample': 48000,
            'text': '今天聊聊第一次访谈时的感受。',
          }),
          TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 'answer',
            'sampleOffset': 1200000,
            'endSample': 1232000,
            'text': '我最在意的是回听时能找到原来的位置。',
          }),
        ];
        final gateway = _FakeSessionExperienceGateway(timeline: items);
        gateway.speakerSnapshot = SpeakerDiarizationSnapshot(
          status: SpeakerDiarizationStatus.ready,
          document: gateway
              ._speakerDocument(
                sessionId: 'session_2',
                requestedSpeakerCount: 2,
              )
              .applyEdit(const SpeakerEdit.rename('speaker_1', '主持人'))
              .applyEdit(const SpeakerEdit.rename('speaker_2', '林老师')),
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(
                initialItems: [
                  _summary(
                    id: 'session_2',
                    title: '周五产品访谈',
                    durationMs: 125000,
                    startedAt: DateTime(2026, 11, 27),
                  ),
                ],
              ),
              _FakeCaptureGateway(),
              experience: gateway,
              theme: speakerOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pumpAndSettle();
        final toggle = find.byKey(const Key('product-playback-toggle'));
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        const resumeAt = 18321;
        gateway.emitPlaybackPosition(resumeAt);
        await tester.pumpAndSettle();
        if (width == 320) {
          await tester.tap(toggle);
          await tester.pumpAndSettle();
        }
        await _tapDetailMenuAction(
          tester,
          const Key('detail-speaker-analysis'),
        );
        final edit = find.byKey(const Key('edit-speaker_2'));
        await Scrollable.ensureVisible(tester.element(edit), alignment: 0.5);
        await tester.pumpAndSettle();
        await tester.tap(edit);
        await tester.pumpAndSettle();
        final preview = find.byKey(const Key('speaker-preview'));
        expect(preview.hitTestable(), findsOneWidget);
        if (speakerOutput != null) {
          await saveAcceptanceFrame(tester, speakerOutput, width, 'editor');
        }
        await tester.tap(preview);
        await tester.pumpAndSettle();
        expect(gateway.current.positionSample, 1000000);
        expect(gateway.lastEndSample, 1080000);
        expect(gateway.lastAnchorType, 'speaker-preview');
        if (width == 390) {
          gateway.emitPlaybackPosition(1080000, state: 'completed');
          await tester.pumpAndSettle();
          expect(gateway.current.positionSample, resumeAt);
          expect(gateway.current.isPlaying, isTrue);
        }
        Navigator.pop(tester.element(preview));
        await tester.pumpAndSettle();
        expect(gateway.current.positionSample, resumeAt);
        expect(gateway.current.isPlaying, width == 390);
        expect(gateway.current.anchorType, 'session');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        final tab = find.byKey(const Key('detail-fulltext-tab'));
        final detailList = find
            .descendant(
              of: find.byKey(const Key('product-session-detail')),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(tab, -160, scrollable: detailList);
        await Scrollable.ensureVisible(tester.element(tab), alignment: 0.4);
        await tester.pumpAndSettle();
        await tester.tap(tab);
        await tester.pumpAndSettle();
        final reading = tester.widget<VirtualFullText>(
          find.byType(VirtualFullText),
        );
        expect(reading.speakerLabels.values.whereType<String>(), [
          '主持人',
          '林老师',
        ]);
        expect(reading.text.contains('主持人'), isFalse);
        expect(reading.text.contains(items.last.text), isTrue);
        await tester.scrollUntilVisible(
          find.text(items.last.text),
          120,
          scrollable: find
              .descendant(
                of: find.byType(VirtualFullText),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('林老师').hitTestable(), findsOneWidget);
        if (speakerOutput != null) {
          await saveAcceptanceFrame(tester, speakerOutput, width, 'reader');
        }
        final readerPosition = reading.controller.offset;
        await _tapDetailMenuAction(tester, const Key('detail-review-speakers'));
        final selector = find.byKey(const Key('review-speaker-selector'));
        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.text('林老师').last);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('speaker-name-input')))
              .controller!
              .text,
          '林老师',
        );
        if (speakerOutput != null) {
          await saveAcceptanceFrame(
            tester,
            speakerOutput,
            width,
            'reader-editor',
          );
        }
        await tester.tap(find.byTooltip(l10n.close));
        await tester.pumpAndSettle();
        expect(reading.controller.offset, closeTo(readerPosition, 1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'speaker names and merges update the timeline and can be undone',
    (tester) async {
      final experience = _FakeSessionExperienceGateway();
      experience.speakerSnapshot = SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: experience._speakerDocument(
          sessionId: 'session_2',
          requestedSpeakerCount: 3,
        ),
      );
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
      await tester.ensureVisible(find.byKey(const Key('edit-speaker_1')));
      await tester.tap(find.byKey(const Key('edit-speaker_1')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('save-speaker-name')))
            .onPressed,
        isNull,
      );
      await tester.enterText(find.byKey(const Key('speaker-name-input')), '小林');
      await tester.pump();
      await tester.tap(find.byKey(const Key('save-speaker-name')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('speaker-name-input')), findsNothing);
      expect(
        experience.speakerSnapshot.document!.displayName('speaker_1'),
        '小林',
      );
      expect(find.text('小林'), findsWidgets);

      await tester.ensureVisible(find.byKey(const Key('edit-speaker_3')));
      await tester.tap(find.byKey(const Key('edit-speaker_3')));
      await tester.pumpAndSettle();
      final expand = find.byKey(const Key('expand-speaker-merge'));
      await tester.ensureVisible(expand);
      await tester.tap(expand);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('speaker-merge-target')));
      await tester.tap(find.byKey(const Key('speaker-merge-target')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('小林').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('merge-speakers')));
      await tester.tap(find.byKey(const Key('merge-speakers')));
      await tester.pumpAndSettle();
      expect(experience.speakerSnapshot.document!.speakerCount, 2);
      expect(find.byKey(const Key('edit-speaker_3')), findsNothing);
      expect(find.text('说话人分析 · 2 人'), findsOneWidget);
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('speaker-result-actions'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('speaker-result-actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('undo-speaker-edit')));
      await tester.pumpAndSettle();
      expect(experience.speakerSnapshot.document!.speakerCount, 3);
      expect(
        experience.speakerSnapshot.document!.displayName('speaker_1'),
        '小林',
      );
      expect(find.byKey(const Key('edit-speaker_3')), findsOneWidget);

      await tester.tap(find.byKey(const Key('correct-speaker-count')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('speaker-rebuild-replaces-edits')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('speaker analysis can use a known speaker count', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final experience = _FakeSessionExperienceGateway(
      timeline: List.generate(
        40,
        (index) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'speaker_entry_$index',
          'sampleOffset': index * 32000,
          'endSample': (index + 1) * 32000,
          'text': '第 $index 段访谈内容。',
        }),
      ),
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('detail-speaker-analysis'));
    final analyze = find.byKey(const Key('analyze-speakers'));
    // The analysis tools are reachable from the menu regardless of list length.
    expect(analyze.hitTestable(), findsOneWidget);
    await tester.tap(analyze);
    await tester.pumpAndSettle();

    expect(find.text('说话人分析'), findsWidgets);
    final confirm = find.byKey(const Key('confirm-speaker-analysis'));
    expect(confirm.hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('speaker-count-selector')));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(844, 390);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(confirm.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(390, 844);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('speaker-count-2')).last);
    await tester.pumpAndSettle();
    expect(confirm.hitTestable(), findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(experience.lastRequestedSpeakerCount, 2);
    expect(experience.speakerAnalysisCount, 1);
    await tester.pumpAndSettle();
    expect(find.text('说话人分析 · 2 人'), findsOneWidget);
    expect(find.text('本地分析 · 已指定 2 人'), findsOneWidget);
  });

  testWidgets('re-entered detail reconnects to running speaker analysis', (
    tester,
  ) async {
    final analysis = Completer<SpeakerDiarizationDocument>();
    final experience = _FakeSessionExperienceGateway(
      speakerSnapshot: const SpeakerDiarizationSnapshot.processing(
        requestedSpeakerCount: 2,
      ),
      speakerAnalysisFuture: analysis.future,
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byKey(const Key('product-session-actions')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const Key('detail-speaker-analysis')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(experience.speakerAnalysisCount, 1);
    expect(experience.lastRequestedSpeakerCount, 2);
    expect(find.text('正在按 2 人分析，离开页面后仍会继续。'), findsOneWidget);
    experience.speakerSnapshot = const SpeakerDiarizationSnapshot.processing(
      requestedSpeakerCount: 2,
      progressMessage: '正在处理第 2/19 段 · 25% · 已用时 2:30',
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.textContaining('正在处理第 2/19 段'), findsOneWidget);
    expect(find.textContaining('关闭 App 会中断'), findsOneWidget);
    expect(experience.speakerAnalysisCount, 1);

    analysis.complete(
      SpeakerDiarizationDocument(
        sessionId: 'session_2',
        modelId: speakerDiarizationModelId,
        sourceAudioSamples: 2_000_000,
        sampleRate: 16000,
        sourceChunkFingerprint: 'sha256:test',
        createdAt: '2026-09-07T00:00:00Z',
        segments: const [
          SpeakerDiarizationSegment(
            speakerId: 'speaker_1',
            startSample: 0,
            endSample: 1_000_000,
          ),
          SpeakerDiarizationSegment(
            speakerId: 'speaker_2',
            startSample: 1_000_000,
            endSample: 2_000_000,
          ),
        ],
        processingMs: 10,
        realTimeFactor: 0.1,
        peakRssBytes: 1,
        windowCount: 1,
        requestedSpeakerCount: 2,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('说话人分析 · 2 人'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('opens raw timeline and plays exact anchor samples', (
    tester,
  ) async {
    final speakerDocument = SpeakerDiarizationDocument(
      sessionId: 'session_2',
      modelId: speakerDiarizationModelId,
      sourceAudioSamples: 2_000_000,
      sampleRate: 16000,
      sourceChunkFingerprint: 'sha256:test',
      createdAt: '2026-09-05T00:00:00Z',
      segments: const [
        SpeakerDiarizationSegment(
          speakerId: 'speaker_1',
          startSample: 0,
          endSample: 2_000_000,
        ),
      ],
      processingMs: 10,
      realTimeFactor: 0.1,
      peakRssBytes: 1,
      windowCount: 1,
    );
    final experience = _FakeSessionExperienceGateway(
      speakerSnapshot: SpeakerDiarizationSnapshot(
        status: SpeakerDiarizationStatus.ready,
        document: speakerDocument,
      ),
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    expect(find.text('时间线'), findsOneWidget);
    expect(find.byKey(const Key('detail-ai-summary-tab')), findsOneWidget);
    expect(find.byKey(const Key('product-session-ai')), findsOneWidget);
    expect(find.text('说话人分析 · 1 人'), findsNothing);
    expect(find.text('说话人 1'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('这是一条产品转写。'),
      120,
      scrollable: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    expect(find.text('这是一条产品转写。'), findsOneWidget);
    expect(find.byKey(const Key('product-playback-slider')), findsOneWidget);
    final historyTime = find.byKey(
      const ValueKey('timeline-time-seg_product_1'),
    );
    final historyRail = find.byKey(
      const ValueKey('timeline-rail-seg_product_1'),
    );
    final historyContent = find.byKey(
      const ValueKey('product-timeline-seg_product_1'),
    );
    expect(historyTime, findsOneWidget);
    expect(historyRail, findsOneWidget);
    final historyContentRect = tester.getRect(historyContent);
    expect(
      tester.getCenter(historyTime).dx,
      inInclusiveRange(historyContentRect.left, historyContentRect.right),
    );
    expect(tester.getCenter(historyRail).dx, lessThan(historyContentRect.left));
    expect(
      tester.getBottomLeft(historyTime).dy,
      lessThan(tester.getTopLeft(find.text('这是一条产品转写。')).dy),
    );

    final initialPlaybackButton = tester.widget<IconButton>(
      find.byKey(const Key('product-playback-toggle')),
    );
    expect(initialPlaybackButton.onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('product-playback-toggle')));
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 0);
    expect(experience.lastAnchorId, 'session_2');
    expect(experience.lastAnchorType, 'session');
    await tester.tap(find.byKey(const Key('product-playback-sound')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('product-playback-stop')));
    await tester.tap(find.byKey(const Key('product-playback-stop')));
    await tester.pumpAndSettle();

    final transcriptCard = find.byKey(
      const ValueKey('product-timeline-seg_product_1'),
    );
    await tester.ensureVisible(transcriptCard);
    await tester.pumpAndSettle();
    await tester.tap(transcriptCard);
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 16000);
    expect(experience.lastAnchorType, 'transcript');
    expect(find.byKey(const Key('product-playback-slider')), findsOneWidget);

    await tester.drag(
      find.descendant(
        of: find.byKey(const Key('product-session-detail')),
        matching: find.byType(ListView),
      ),
      const Offset(0, 600),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
    await tester.pumpAndSettle();
    expect(find.text('连续全文'), findsOneWidget);
    expect(find.textContaining('这是一条产品转写。'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('play-fulltext-seg_product_1')),
      findsNothing,
    );
    expect(find.byKey(const Key('speaker-full-text-content')), findsNothing);
    expect(find.byKey(const Key('correct-speaker-count')), findsNothing);
    expect(
      tester.widget<VirtualFullText>(find.byType(VirtualFullText)).text,
      startsWith('这是一条产品转写。'),
    );

    await tester.tap(find.byKey(const Key('detail-timeline-tab')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('product-playback-toggle')));
    await tester.pumpAndSettle();
    expect(experience.pauseCount, 1);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('play-image-evt_image_product')),
      300,
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('play-image-evt_image_product')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('play-image-evt_image_product')),
    );
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 64000);
    expect(experience.lastAnchorType, 'image');

    final imagePreview = find.byKey(
      const ValueKey('open-image-/tmp/missing-product-image.jpg'),
    );
    await tester.ensureVisible(imagePreview);
    await tester.pumpAndSettle();
    await tester.tap(imagePreview);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('play-from-original-image')), findsOneWidget);
    final photo = tester.widget<Image>(
      find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.byType(Image),
      ),
    );
    expect(find.text('00:00:04'), findsOneWidget);
    await tester.tap(find.byKey(const Key('play-from-original-image')));
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 64000);
    expect(experience.lastAnchorType, 'image');

    await tester.drag(
      find.byKey(const Key('product-playback-slider')),
      const Offset(80, 0),
    );
    await tester.pumpAndSettle();
    expect(experience.seekCount, 1);
    expect(experience.current.positionSample, greaterThan(64000));

    // Render the viewer's actual failure state without waiting for operating
    // system file IO inside the widget test's fake clock.
    await tester.pumpWidget(
      MaterialApp(
        key: const ValueKey('original-photo-error'),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => photo.errorBuilder!(
            context,
            const FileSystemException('Missing file'),
            null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.originalPhotoUnavailable), findsOneWidget);
  });

  test(
    'tapping a bookmark keeps it selected among simultaneous timeline events',
    () async {
      TimelineItem event(String id, int seconds, String type) =>
          TimelineItem.fromMap({
            'eventId': id,
            'kind': 'captureEvent',
            'type': type,
            'captureState': 'committed',
            'sampleOffset': seconds * 16000,
          });
      final bookmark = event('mark_tea', 21, 'bookmark');
      final resume = event('resume_tea', 21, 'recordingResumed');
      final next = event('thought_tea', 25, 'thought');
      final gateway = _FakeSessionExperienceGateway(
        timeline: [bookmark, resume, next],
        playbackDurationMs: 34000,
      );
      final controller = SessionDetailController(
        session: _summary(
          id: 'session_2',
          title: '访谈',
          startedAt: DateTime(2026),
          durationMs: 34000,
        ),
        gateway: gateway,
      );
      await controller.initialize();
      addTearDown(controller.dispose);
      await controller.playFrom(bookmark);
      expect(gateway.lastAnchorId, 'mark_tea');
      expect(controller.currentPlaybackItemId, 'mark_tea');
      gateway.emitPlaybackPosition(22 * 16000);
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentPlaybackItemId, 'mark_tea');
      await controller.togglePlayback();
      expect(controller.currentPlaybackItemId, 'mark_tea');
      await controller.seekToMs(22000);
      expect(controller.currentPlaybackItemId, 'resume_tea');
      await controller.playFrom(bookmark);
      gateway.emitPlaybackPosition(25 * 16000);
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentPlaybackItemId, 'thought_tea');
      await controller.playFrom(resume);
      expect(controller.currentPlaybackItemId, 'resume_tea');
    },
  );

  testWidgets(
    'playback follows position samples until manual scrolling pauses it',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final timeline = List<TimelineItem>.generate(
        14,
        (index) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'playback_segment_$index',
          'sampleOffset': index * 16000,
          'endSample': (index + 1) * 16000,
          'startMs': index * 1000,
          'endMs': (index + 1) * 1000,
          'text': '播放跟随测试第 ${index + 1} 段，保留真实 sample 锚点。',
        }),
      );
      final experience = _FakeSessionExperienceGateway(timeline: timeline);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();

      final first = find.byKey(
        const ValueKey('product-timeline-playback_segment_0'),
      );
      await tester.scrollUntilVisible(first, 180);
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(experience.lastAnchorId, 'playback_segment_0');

      experience.emitPlaybackPosition(9 * 16000);
      await tester.pumpAndSettle();
      final ninth = find.byKey(
        const ValueKey('product-timeline-playback_segment_9'),
      );
      expect(ninth, findsOneWidget);
      expect(tester.widget<Material>(ninth).color, ProductColors.forestSoft);
      expect(experience.lastAnchorId, 'playback_segment_0');

      final detailList = find.descendant(
        of: find.byKey(const Key('product-session-detail')),
        matching: find.byType(ListView),
      );
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: detailList, matching: find.byType(Scrollable)),
      );
      await tester.drag(detailList, const Offset(0, 320));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail-return-to-playback')),
        findsOneWidget,
      );
      final pausedOffset = scrollable.position.pixels;

      experience.emitPlaybackPosition(12 * 16000);
      await tester.pump(const Duration(milliseconds: 300));
      expect(scrollable.position.pixels, closeTo(pausedOffset, 1));
      expect(
        find.byKey(const Key('detail-return-to-playback')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('detail-return-to-playback')));
      await tester.pumpAndSettle();
      final twelfth = find.byKey(
        const ValueKey('product-timeline-playback_segment_12'),
      );
      expect(twelfth, findsOneWidget);
      expect(tester.widget<Material>(twelfth).color, ProductColors.forestSoft);
      expect(find.byKey(const Key('detail-return-to-playback')), findsNothing);

      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      expect(experience.pauseCount, 1);
      expect(tester.widget<Material>(twelfth).color, ProductColors.forestSoft);
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      expect(experience.resumeCount, 1);
      expect(tester.widget<Material>(twelfth).color, ProductColors.forestSoft);
    },
  );

  testWidgets(
    'playback follow materializes timeline pages beyond fifty items',
    (tester) async {
      final timeline = List<TimelineItem>.generate(
        65,
        (index) => TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'paged_segment_$index',
          'sampleOffset': index * 16000,
          'endSample': (index + 1) * 16000,
          'startMs': index * 1000,
          'endMs': (index + 1) * 1000,
          'text': '分页播放跟随第 ${index + 1} 段。',
        }),
      );
      final experience = _FakeSessionExperienceGateway(timeline: timeline);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();

      experience.emitPlaybackPosition(60 * 16000);
      await tester.pumpAndSettle();

      final target = find.byKey(
        const ValueKey('product-timeline-paged_segment_60'),
      );
      expect(target, findsOneWidget);
      expect(tester.widget<Material>(target).color, ProductColors.forestSoft);
    },
  );

  testWidgets('timeline defaults to refined text and switches to live source', (
    tester,
  ) async {
    final rawTimeline = _FakeSessionExperienceGateway().timelineItems;
    final sources = refinementTimelineSources(rawTimeline);
    final experience = _FakeSessionExperienceGateway(
      timeline: rawTimeline,
      refinementSnapshot: FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument(
          sessionId: 'session_2',
          modelId: senseVoiceFullTextModelId,
          fullText: '这是一条精修后的产品转写。',
          sourceAudioSamples: 2_000_000,
          sampleRate: 16000,
          createdAt: DateTime.utc(2026, 8, 30),
          segments: const [],
          initializationMs: 1,
          decodeMs: 10,
          realTimeFactor: 0.1,
          peakRssBytes: 1,
          sourceTimelineFingerprint: sourceTimelineFingerprint(sources),
          composerVersion: refinedTimelineComposerVersion,
          timelineProjection: const [
            RefinedTimelineSegment(
              segmentId: 'seg_product_1',
              startSample: 16000,
              endSample: 32000,
              refinedText: '这是一条精修后的产品转写。',
              fallback: false,
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();

    expect(find.text('这是一条精修后的产品转写。'), findsOneWidget);
    expect(find.text('这是一条产品转写。'), findsNothing);
    expect(find.text('精修文字'), findsOneWidget);
    expect(find.text('SenseVoice · 精修后可按原时间回听'), findsOneWidget);

    await tester.tap(find.byKey(const Key('timeline-text-layer-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('timeline-text-layer-live')));
    await tester.pumpAndSettle();

    expect(find.text('实时原文'), findsOneWidget);
    expect(find.text('这是一条产品转写。'), findsOneWidget);
    expect(find.text('这是一条精修后的产品转写。'), findsNothing);
    expect(find.text('录音时的实时转写'), findsOneWidget);

    final detailList = find.descendant(
      of: find.byKey(const Key('product-session-detail')),
      matching: find.byType(ListView),
    );
    await tester.drag(detailList, const Offset(0, -180));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('product-timeline-seg_product_1')),
    );
    await tester.pumpAndSettle();
    expect(experience.lastPlaybackSample, 16000);
    expect(experience.lastAnchorId, 'seg_product_1');
    expect(experience.lastAnchorType, 'transcript');

    await tester.drag(detailList, const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('timeline-text-layer-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('timeline-text-layer-refined')));
    await tester.pumpAndSettle();
    expect(find.text('这是一条精修后的产品转写。'), findsOneWidget);
  });

  for (final anchorIndex in [8, 38]) {
    testWidgets(
      'refinement completion preserves the visible source after regrouping: $anchorIndex',
      (tester) async {
        final refinementCompleter = Completer<FullTextRefinementSnapshot>();
        final timeline = List<TimelineItem>.generate(
          80,
          (index) => TimelineItem.fromMap({
            'kind': 'transcript',
            'segmentId': 'seg_scroll_$index',
            'sampleOffset': index * 16000,
            'endSample': (index + 1) * 16000,
            'startMs': index * 1000,
            'endMs': (index + 1) * 1000,
            'text': '第 ${index + 1} 段实时原文。',
          }),
        );
        final sources = refinementTimelineSources(timeline);
        final readySnapshot = FullTextRefinementSnapshot(
          status: FullTextRefinementStatus.ready,
          document: RefinedFullTextDocument(
            sessionId: 'session_2',
            modelId: senseVoiceFullTextModelId,
            fullText: '滚动锚点精修全文。',
            sourceAudioSamples: 80 * 16000,
            sampleRate: 16000,
            createdAt: DateTime.utc(2026, 8, 30),
            segments: const [],
            initializationMs: 1,
            decodeMs: 10,
            realTimeFactor: 0.1,
            peakRssBytes: 1,
            sourceTimelineFingerprint: sourceTimelineFingerprint(sources),
            composerVersion: refinedTimelineComposerVersion,
            timelineProjection: List<RefinedTimelineSegment>.generate(
              80,
              (index) => RefinedTimelineSegment(
                segmentId: 'seg_scroll_$index',
                startSample: index * 16000,
                endSample: (index + 1) * 16000,
                refinedText: index < 8
                    ? '第 ${index + 1} 段精修文字，${'补充上下文，' * 12}'
                    : '第 ${index + 1} 段精修文字。',
                fallback: false,
              ),
            ),
          ),
        );
        final experience = _FakeSessionExperienceGateway(
          timeline: timeline,
          refinementFuture: refinementCompleter.future,
        );
        await tester.pumpWidget(
          _testApp(
            _FakeSessionRepository(),
            _FakeCaptureGateway(),
            experience: experience,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pumpAndSettle();

        final anchor = find.byKey(
          ValueKey('product-timeline-seg_scroll_$anchorIndex'),
        );
        await tester.scrollUntilVisible(anchor, 240);
        await tester.ensureVisible(anchor);
        await tester.pumpAndSettle();
        double glyphTop(String needle) {
          final paragraph = find
              .byType(RichText)
              .evaluate()
              .map((e) => e.renderObject)
              .whereType<RenderParagraph>()
              .singleWhere((r) => r.text.toPlainText().contains(needle));
          final start = paragraph.text.toPlainText().indexOf(needle);
          final box = paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: start, extentOffset: start + 1),
              )
              .first;
          return box.top + paragraph.localToGlobal(Offset.zero).dy;
        }

        final before = glyphTop('第 ${anchorIndex + 1} 段实时原文。');

        refinementCompleter.complete(readySnapshot);
        await tester.pumpAndSettle();

        final after = glyphTop('第 ${anchorIndex + 1} 段精修文字。');
        expect((after - before).abs(), lessThan(1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('shows SenseVoice refined paragraphs in the full-text view', (
    tester,
  ) async {
    final experience = _FakeSessionExperienceGateway(
      refinementSnapshot: FullTextRefinementSnapshot(
        status: FullTextRefinementStatus.ready,
        document: RefinedFullTextDocument(
          sessionId: 'session_2',
          modelId: senseVoiceFullTextModelId,
          fullText: '这是带标点的第一段。\n\nGood morning, MomentAI.',
          sourceAudioSamples: 2000000,
          sampleRate: 16000,
          createdAt: DateTime.utc(2026, 8, 28, 15),
          segments: const [],
          initializationMs: 2800,
          decodeMs: 7000,
          realTimeFactor: 0.07,
          peakRssBytes: 800000000,
        ),
      ),
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail-fulltext-tab')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('refined-full-text-card')), findsOneWidget);
    expect(find.text('SenseVoice · 本地精修'), findsOneWidget);
    final reader = tester.widget<VirtualFullText>(find.byType(VirtualFullText));
    expect(reader.text, startsWith('这是带标点的第一段。\n\nGood morning, MomentAI.'));
    expect(reader.attachments, isNotEmpty);
    expect(reader.attachments.every((a) => a.unplaced), isTrue);
  });

  testWidgets('generates verified export summary and opens sharing', (
    tester,
  ) async {
    final experience = _FakeSessionExperienceGateway();
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();

    await _tapDetailMenuAction(tester, const Key('product-session-export'));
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

  testWidgets('never exposes failed capture events as playable anchors', (
    tester,
  ) async {
    final experience = _FakeSessionExperienceGateway(
      timeline: [
        TimelineItem.fromMap({
          'kind': 'captureEvent',
          'eventId': 'evt_failed_thought',
          'type': 'thought',
          'captureState': 'failed',
          'sampleOffset': 32000,
          'atMs': 2000,
          'text': '未提交的随想',
        }),
        TimelineItem.fromMap({
          'kind': 'captureEvent',
          'eventId': 'evt_failed_image',
          'type': 'image',
          'captureState': 'failed',
          'sampleOffset': 48000,
          'atMs': 3000,
        }),
      ],
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: experience,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();

    expect(find.text('此项未保存，无法从这里回听。'), findsNWidgets(2));
    final thoughtCard = find.byKey(
      const ValueKey('product-timeline-evt_failed_thought'),
    );
    final thoughtTap = tester.widget<InkWell>(
      find.descendant(of: thoughtCard, matching: find.byType(InkWell)).first,
    );
    expect(thoughtTap.onTap, isNull);
    final imagePlay = tester.widget<TextButton>(
      find.byKey(const ValueKey('play-image-evt_failed_image')),
    );
    expect(imagePlay.onPressed, isNull);
    final imagePreview = tester.widget<InkWell>(
      find.byKey(const ValueKey('open-image-')),
    );
    expect(imagePreview.onTap, isNull);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('open-image-')),
        matching: find.text(l10n.originalPhotoUnavailable),
      ),
      findsOneWidget,
    );
    expect(experience.lastPlaybackSample, -1);
  });

  testWidgets(
    'shares text markdown and audio independently with duplicate protection',
    (tester) async {
      final transfer = _FakeTransferGateway();
      final experience = _FakeSessionExperienceGateway();
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
          transfer: transfer,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('product-session-export'));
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
    final transfer = _FakeTransferGateway();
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
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        experience: _FakeSessionExperienceGateway(
          timeline: raw.map(TimelineItem.fromMap).toList(),
        ),
        transfer: transfer,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('product-session-export'));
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
        final transfer = _FakeTransferGateway();
        final session = _summary(
          id: 'session_interview',
          title: '周五产品访谈',
          originalAudioName: '访谈.MP3',
          startedAt: DateTime(2026, 8, 18),
          durationMs: 136000,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(initialItems: [session]),
              _FakeCaptureGateway(),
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
        await _tapDetailMenuAction(tester, const Key('product-session-export'));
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
      final transfer = _FakeTransferGateway()..readTextGate = Completer<void>();
      final first = '${'甲' * 110}。';
      final second = '${'乙' * 110}。';
      final experience = _FakeSessionExperienceGateway(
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
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          experience: experience,
          transfer: transfer,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('product-session-export'));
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
    final transfer = _FakeTransferGateway()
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
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        transfer: transfer,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('product-session-export'));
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
      final transfer = _FakeTransferGateway()..readTextGate = Completer<void>();
      var clipboardWrites = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') clipboardWrites++;
          return null;
        },
      );
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          transfer: transfer,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
      await tester.pumpAndSettle();
      await _tapDetailMenuAction(tester, const Key('product-session-export'));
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
      final repository = _FakeSessionRepository();
      final transfer = _FakeTransferGateway(repository: repository)
        ..commitGate = Completer<void>();
      await tester.pumpWidget(
        _testApp(repository, _FakeCaptureGateway(), transfer: transfer),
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
      final experience = _FakeSessionExperienceGateway();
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
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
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
    final repository = _FakeSessionRepository();
    final transfer = _FakeTransferGateway(repository: repository);
    await tester.pumpWidget(
      _testApp(repository, _FakeCaptureGateway(), transfer: transfer),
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
        final transfer = _FakeTransferGateway()
          ..pickError = PlatformException(
            code: 'transfer_invalid',
            message: 'manifest 文件大小或 SHA-256 校验失败。',
          );
        await tester.pumpWidget(
          _testApp(
            _FakeSessionRepository(),
            _FakeCaptureGateway(),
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
        final experience = _FakeSessionExperienceGateway()
          ..manualRefinementGate = Completer<void>();
        await tester.pumpWidget(
          _testApp(
            _FakeSessionRepository(),
            _FakeCaptureGateway(),
            experience: experience,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('product-session-session_2')),
        );
        await tester.pumpAndSettle();
        await _tapDetailMenuAction(tester, const Key('detail-refine-fulltext'));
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
        await _tapDetailMenuAction(tester, const Key('detail-refine-fulltext'));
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
    final transfer = _FakeTransferGateway();
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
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
    final transfer = _FakeTransferGateway();
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        transfer: transfer,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('product-session-export'));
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

  testWidgets('commits photo thought and bookmark before showing them', (
    tester,
  ) async {
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await _startProductCapture(tester);

    await tester.tap(find.byKey(const Key('product-capture-bookmark')));
    await tester.pumpAndSettle();
    expect(capture.bookmarkCount, 1);
    final bookmarkCard = find.byKey(
      const ValueKey('product-timeline-evt_bookmark_1'),
    );
    await tester.scrollUntilVisible(bookmarkCard, 180);
    expect(bookmarkCard, findsOneWidget);
    expect(
      find.descendant(of: bookmarkCard, matching: find.text('重点')),
      findsOneWidget,
    );

    await tester.ensureVisible(
      find.byKey(const Key('product-capture-thought')),
    );
    await tester.tap(find.byKey(const Key('product-capture-thought')));
    await tester.pumpAndSettle();
    final saveThought = tester.widget<FilledButton>(
      find.byKey(const Key('save-product-thought')),
    );
    expect(saveThought.onPressed, isNull);
    await tester.enterText(
      find.byKey(const Key('product-thought-input')),
      '先确认用户真正需要什么。',
    );
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('save-product-thought')));
    await tester.tap(find.byKey(const Key('save-product-thought')));
    await tester.pumpAndSettle();
    expect(capture.thoughts, ['先确认用户真正需要什么。']);
    await tester.scrollUntilVisible(find.text('先确认用户真正需要什么。'), 180);
    expect(find.text('先确认用户真正需要什么。'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('product-capture-photo')));
    await tester.tap(find.byKey(const Key('product-capture-photo')));
    await tester.pumpAndSettle();
    expect(find.text('拍照时，录音会继续'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm-open-product-camera')));
    await tester.pumpAndSettle();
    expect(capture.cameraCount, 1);
    final imageCard = find.byKey(
      const ValueKey('product-timeline-evt_image_1'),
    );
    await tester.scrollUntilVisible(imageCard, 180);
    expect(imageCard, findsOneWidget);
    expect(
      find.descendant(of: imageCard, matching: find.text('照片')),
      findsOneWidget,
    );
  });

  testWidgets(
    'shows committed live transcripts directly in the recording timeline',
    (tester) async {
      final capture = _FakeCaptureGateway();
      capture.timelineItems.add(
        TimelineItem.fromMap({
          'kind': 'transcript',
          'segmentId': 'capture_transcript_1',
          'sampleOffset': 16000,
          'startMs': 1000,
          'endMs': 2000,
          'text': '这是一段已提交的实时转写。',
        }),
      );
      await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await _startProductCapture(tester);

      await tester.drag(
        find.byKey(const Key('product-capture-page')),
        const Offset(0, -360),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('product-timeline-capture_transcript_1')),
        findsOneWidget,
      );
      final captureTime = find.byKey(
        const ValueKey('timeline-time-capture_transcript_1'),
      );
      final captureRail = find.byKey(
        const ValueKey('timeline-rail-capture_transcript_1'),
      );
      final captureContent = find.byKey(
        const ValueKey('product-timeline-capture_transcript_1'),
      );
      expect(captureTime, findsOneWidget);
      expect(captureRail, findsOneWidget);
      final captureContentRect = tester.getRect(captureContent);
      expect(
        tester.getCenter(captureTime).dx,
        inInclusiveRange(captureContentRect.left, captureContentRect.right),
      );
      expect(
        tester.getCenter(captureRail).dx,
        lessThan(captureContentRect.left),
      );
      expect(
        tester.getBottomLeft(captureTime).dy,
        lessThan(tester.getTopLeft(find.text('这是一段已提交的实时转写。')).dy),
      );
      expect(find.byKey(const Key('capture-fulltext-tab')), findsNothing);
      expect(find.byKey(const Key('capture-timeline-tab')), findsNothing);
      expect(find.text('这是一段已提交的实时转写。'), findsOneWidget);
      expect(find.byKey(const Key('product-capture-photo')), findsOneWidget);
      expect(find.byKey(const Key('end-product-recording')), findsOneWidget);
    },
  );

  testWidgets('live timeline follows new items until the user scrolls away', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final capture = _FakeCaptureGateway();
    capture.timelineItems.addAll(
      List.generate(8, (index) => _captureTranscript(index)),
    );
    await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await _startProductCapture(tester);

    final captureList = find.byKey(const Key('product-capture-page'));
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: captureList, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    expect(scrollable.position.extentAfter, lessThan(1));

    scrollable.position.jumpTo(
      (scrollable.position.maxScrollExtent - 320).clamp(
        0,
        scrollable.position.maxScrollExtent,
      ),
    );
    ScrollUpdateNotification(
      metrics: scrollable.position,
      context: tester.element(captureList),
      dragDetails: DragUpdateDetails(
        globalPosition: Offset.zero,
        delta: Offset(0, 20),
        primaryDelta: 20,
      ),
      scrollDelta: -20,
    ).dispatch(tester.element(captureList));
    await tester.pump();
    expect(scrollable.position.extentAfter, greaterThan(24));
    expect(find.byKey(const Key('capture-jump-to-latest')), findsOneWidget);
    final pausedOffset = scrollable.position.pixels;

    capture.timelineItems.add(_captureTranscript(8));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(scrollable.position.pixels, closeTo(pausedOffset, 1));
    expect(find.byKey(const Key('capture-jump-to-latest')), findsOneWidget);

    await tester.tap(find.byKey(const Key('capture-jump-to-latest')));
    await tester.pumpAndSettle();
    expect(scrollable.position.extentAfter, lessThan(1));
    expect(
      find.byKey(const ValueKey('product-timeline-capture_transcript_8')),
      findsOneWidget,
    );
  });

  testWidgets('leaves capture for home without stopping active recording', (
    tester,
  ) async {
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await _startProductCapture(tester);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('返回首页并继续录音？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm-background-recording')));
    await tester.pumpAndSettle();

    expect(capture.stopCount, 0);
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const Key('product-primary-action')),
          )
          .tooltip,
      l10n.keepRecording,
    );
    expect(find.text('正在录音'), findsWidgets);

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('product-model-version')).hitTestable(),
      220,
    );
    await tester.tap(find.byKey(const Key('product-model-version')));
    await tester.pumpAndSettle();
    expect(find.textContaining('录音正在进行'), findsOneWidget);
  });

  testWidgets(
    'Android interruption offers explicit resume without changing iOS behavior',
    (tester) async {
      final capture = _FakeCaptureGateway(startState: 'interrupted');
      await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await _startProductCapture(tester);
      expect(find.byTooltip(l10n.waitingToResume), findsOneWidget);
      capture.current = PoCSnapshot.fromMap({
        'state': 'interrupted',
        'canResumeAfterInterruption': true,
        'sessionId': 'session_active',
        'directory': '/tmp/session_active',
        'capturedMs': 2000,
        'committedMs': 2000,
      });
      capture.emit(capture.current);
      await tester.pumpAndSettle();
      expect(find.byTooltip('继续录音'), findsOneWidget);
      await tester.tap(find.byKey(const Key('toggle-product-recording-pause')));
      await tester.pumpAndSettle();
      expect(capture.recordingResumeCount, 1);
      expect(capture.current.sessionId, 'session_active');
      expect(capture.current.state, 'recording');
    },
  );

  testWidgets('disables atomic capture actions while audio is interrupted', (
    tester,
  ) async {
    final capture = _FakeCaptureGateway(startState: 'interrupted');
    await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await _startProductCapture(tester);

    expect(
      find.text(l10n.recordingIsInterruptedWaitingForTheSystem),
      findsOneWidget,
    );
    final photoInkWell = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const Key('product-capture-photo')),
        matching: find.byType(InkWell),
      ),
    );
    final thoughtInkWell = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const Key('product-capture-thought')),
        matching: find.byType(InkWell),
      ),
    );
    final bookmarkInkWell = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const Key('product-capture-bookmark')),
        matching: find.byType(InkWell),
      ),
    );
    expect(photoInkWell.onTap, isNull);
    expect(thoughtInkWell.onTap, isNull);
    expect(bookmarkInkWell.onTap, isNull);
  });

  testWidgets(
    'user pause freezes the sample anchor and resume keeps the same session',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final capture = _FakeCaptureGateway();
      await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
      await tester.pumpAndSettle();
      await _startProductCapture(tester);

      final sessionId = capture.current.sessionId;
      // Pausing first flushes the in-memory tail, so the durable pause anchor
      // must equal the last captured sample rather than the prior high-water.
      final sampleAnchor = capture.current.capturedMs * 16;
      await tester.tap(find.byKey(const Key('toggle-product-recording-pause')));
      await tester.pumpAndSettle();

      expect(capture.recordingPauseCount, 1);
      expect(capture.current.state, 'paused');
      expect(capture.current.sessionId, sessionId);
      expect(capture.current.capturedMs, capture.current.committedMs);
      expect(find.text(l10n.recordingPaused), findsWidgets);
      expect(find.text(l10n.youCanStillAddPhotosNotesAnd), findsOneWidget);
      expect(find.byTooltip('继续录音'), findsOneWidget);
      expect(capture.timelineItems.last.sampleOffset, sampleAnchor);

      final bookmarkInkWell = tester.widget<InkWell>(
        find.descendant(
          of: find.byKey(const Key('product-capture-bookmark')),
          matching: find.byType(InkWell),
        ),
      );
      expect(bookmarkInkWell.onTap, isNotNull);
      await tester.tap(find.byKey(const Key('product-capture-bookmark')));
      await tester.pumpAndSettle();
      expect(capture.bookmarkCount, 1);
      expect(capture.timelineItems.last.sampleOffset, sampleAnchor);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('返回首页并保持暂停？'), findsOneWidget);
      await tester.tap(find.text('留在这里'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('toggle-product-recording-pause')));
      await tester.pumpAndSettle();

      expect(capture.recordingResumeCount, 1);
      expect(capture.current.state, 'recording');
      expect(capture.current.sessionId, sessionId);
      expect(capture.current.committedMs * 16, sampleAnchor);
      final pauseEvents = capture.timelineItems.where(
        (item) =>
            item.type == 'user_pause_began' || item.type == 'user_pause_ended',
      );
      expect(pauseEvents, hasLength(2));
      expect(pauseEvents.map((item) => item.sampleOffset).toSet(), {
        sampleAnchor,
      });
      expect(find.byTooltip('暂停录音'), findsOneWidget);
    },
  );

  testWidgets('a paused recording can still stop and save', (tester) async {
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await _startProductCapture(tester);

    await tester.tap(find.byKey(const Key('toggle-product-recording-pause')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();

    expect(find.text(l10n.audioIsPausedMomentAIWillSaveThe), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pumpAndSettle();

    expect(capture.stopCount, 1);
    expect(capture.current.state, 'completed');
    expect(capture.current.rpoMs, 0);
  });

  testWidgets('keeps capture controls usable at 390pt width', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();
    await _startProductCapture(tester);

    expect(find.byKey(const Key('product-capture-photo')), findsOneWidget);
    expect(find.byKey(const Key('product-capture-thought')), findsOneWidget);
    expect(find.byKey(const Key('product-capture-bookmark')), findsOneWidget);
    expect(find.byKey(const Key('end-product-recording')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [390, 320]) {
    testWidgets(
      'storage management confirms only the selected records at ${width}px',
      (tester) async {
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final repo = _StorageTestRepository();
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              repo,
              _FakeCaptureGateway(),
              theme: storageOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _openSettingsItem(tester, 'settings-storage');
        Future<void> shot(String name) async {
          if (storageOutput != null) {
            await saveAcceptanceFrame(tester, storageOutput, width, name);
          }
        }

        expect(find.text('286 MB'), findsOneWidget);
        await shot('overview');
        await _tapStorage(tester, 'storage-manage-recordings');
        await _tapStorage(tester, 'storage-record-r1');
        await _tapStorage(tester, 'storage-record-r2');
        await shot('selection');
        await _tapStorage(tester, 'storage-delete-selected');
        final sheet = find.byKey(const Key('storage-confirm-sheet'));
        for (final title in ['周五产品访谈', '用户访谈 · 第二轮']) {
          expect(
            find.descendant(of: sheet, matching: find.text(title)),
            findsOneWidget,
          );
        }
        expect(
          find.descendant(of: sheet, matching: find.text('英语练习')),
          findsNothing,
        );
        await shot('confirm');
        await _tapStorage(tester, 'storage-cancel-delete');
        expect(repo.deleteCount, 0);
        await _tapStorage(tester, 'storage-delete-selected');
        await _tapStorage(tester, 'storage-confirm-delete');
        expect(repo.items.map((s) => s.sessionId), ['r3', 'r4', 'r5']);
        expect(repo.deleteCount, 2);
        expect(find.text('259 MB'), findsOneWidget);
        expect(
          find.byKey(const Key('storage-manage-recordings')),
          findsOneWidget,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings-storage')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'storage management retries the remaining selection after a partial deletion',
    (tester) async {
      final repo = _StorageTestRepository()..failId = 'r2';
      await tester.pumpWidget(_testApp(repo, _FakeCaptureGateway()));
      await tester.pumpAndSettle();
      await _openSettingsItem(tester, 'settings-storage');
      for (final key in [
        'storage-manage-recordings',
        'storage-record-r1',
        'storage-record-r2',
        'storage-delete-selected',
        'storage-confirm-delete',
      ]) {
        await _tapStorage(tester, key);
      }
      expect(repo.items.map((s) => s.sessionId), ['r2', 'r3', 'r4', 'r5']);
      expect(find.byKey(const Key('storage-delete-partial')), findsOneWidget);
      repo.failId = null;
      await _tapStorage(tester, 'storage-delete-selected');
      final sheet = find.byKey(const Key('storage-confirm-sheet'));
      expect(
        find.descendant(of: sheet, matching: find.text('周五产品访谈')),
        findsNothing,
      );
      expect(
        find.descendant(of: sheet, matching: find.text('用户访谈 · 第二轮')),
        findsOneWidget,
      );
      await _tapStorage(tester, 'storage-confirm-delete');
      expect(repo.items.map((s) => s.sessionId), ['r3', 'r4', 'r5']);
      expect(repo.deleteCount, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'storage management refresh failure after deletion never repeats the deletion',
    (tester) async {
      final repo = _StorageTestRepository();
      await tester.pumpWidget(_testApp(repo, _FakeCaptureGateway()));
      await tester.pumpAndSettle();
      await _openSettingsItem(tester, 'settings-storage');
      for (final key in [
        'storage-manage-recordings',
        'storage-record-r1',
        'storage-delete-selected',
      ]) {
        await _tapStorage(tester, key);
      }
      repo.failStorage = true;
      await _tapStorage(tester, 'storage-confirm-delete');
      expect(repo.items.map((s) => s.sessionId), ['r2', 'r3', 'r4', 'r5']);
      expect(find.byKey(const Key('storage-delete-partial')), findsNothing);
      expect(find.text('286 MB'), findsNothing);
      expect(find.text('0 B'), findsNothing);
      repo.failStorage = false;
      await _tapStorage(tester, 'storage-retry');
      expect(find.text('282 MB'), findsOneWidget);
      expect(repo.deleteCount, 1);
    },
  );

  testWidgets(
    'storage management scrolls a long confirmation and backs out without deleting',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = _StorageTestRepository();
      final longTitle = List.filled(15, '同一场长访谈的分段文字').join();
      repo.items[0] = _copySummary(repo.items[0], title: longTitle);
      await tester.pumpWidget(_testApp(repo, _FakeCaptureGateway()));
      await tester.pumpAndSettle();
      await _openSettingsItem(tester, 'settings-storage');
      await _tapStorage(tester, 'storage-manage-recordings');
      await _tapStorage(tester, 'storage-record-r1');
      await _tapStorage(tester, 'storage-record-r2');
      await _tapStorage(tester, 'storage-delete-selected');
      final sheet = find.byKey(const Key('storage-confirm-sheet'));
      final list = find
          .descendant(of: sheet, matching: find.byType(Scrollable))
          .first;
      final lastName = find.descendant(
        of: sheet,
        matching: find.text('用户访谈 · 第二轮'),
      );
      await tester.scrollUntilVisible(lastName, 180, scrollable: list);
      expect(lastName.hitTestable(), findsOneWidget);
      expect(
        find.byKey(const Key('storage-confirm-delete')).hitTestable(),
        findsOneWidget,
      );
      await _tapStorage(tester, 'storage-cancel-delete');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('storage-manage-recordings')),
        findsOneWidget,
      );
      expect(repo.deleteCount, 0);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('low space on home opens storage management and returns home', (
    tester,
  ) async {
    final repo = _StorageTestRepository()..lowSpace = true;
    final capture = _FakeCaptureGateway();
    await tester.pumpWidget(_testApp(repo, capture));
    await tester.pumpAndSettle();
    await _tapStorage(tester, 'product-primary-action');
    expect(find.text(l10n.notEnoughStorageToStart), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, l10n.storageManagement));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('storage-management-page')), findsOneWidget);
    expect(find.text('36 MB'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('product-primary-action')).hitTestable(),
      findsOneWidget,
    );
    expect(capture.startTitles, isEmpty);
  });

  testWidgets('keeps the product shell usable at 390pt width', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-primary-action')), findsOneWidget);

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('settings-storage')),
      180,
      scrollable: find
          .descendant(
            of: find.byKey(const PageStorageKey('product-settings')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('settings-storage')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('meets labeled target, iOS target, and contrast guidelines', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();

    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));

    await tester.tap(find.byKey(const Key('tab-ai')));
    await tester.pumpAndSettle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    await _startProductCapture(tester);
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    semantics.dispose();
  });

  testWidgets('keeps core tasks usable with 2x Dynamic Type at 390pt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final capture = _FakeCaptureGateway();
    capture.timelineItems.addAll([
      _captureTranscript(0),
      TimelineItem.fromMap({
        'kind': 'captureEvent',
        'eventId': 'capture_image_accessibility',
        'type': 'image',
        'captureState': 'committed',
        'sampleOffset': 48000,
        'atMs': 3000,
        'assetPath': '/tmp/missing-capture-accessibility-image.jpg',
        'wallTime': '2026-08-30T12:00:03Z',
      }),
    ]);

    await tester.pumpWidget(_testApp(_FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-primary-action')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const PageStorageKey('product-home')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('play-image-evt_image_product')),
      220,
      scrollable: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('settings-storage')),
      180,
      scrollable: find
          .descendant(
            of: find.byKey(const PageStorageKey('product-settings')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('settings-storage')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('首页').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('product-primary-action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-capture-page')), findsOneWidget);
    await tester.drag(
      find.byKey(const Key('product-capture-page')),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(
        const ValueKey('product-timeline-capture_image_accessibility'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('end-product-recording')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps recovery and denied permissions usable at 2x text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    const candidate = RecoveryCandidate(
      sessionId: 'session_accessibility_recovery',
      directory: '/tmp/session_accessibility_recovery',
      state: 'recording',
      committedMs: 52000,
      rpoMs: 1200,
      rpoPass: true,
      title: '需要安全恢复的现场访谈',
      imageCommittedCount: 3,
      imagePendingCount: 1,
    );
    final system = _FakeProductSystemGateway(
      microphonePermission: ProductPermissionStatus.denied,
      cameraPermission: ProductPermissionStatus.restricted,
    );
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(
          recoveryScans: const [
            [candidate],
          ],
        ),
        system: system,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('查看并恢复'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('查看并恢复'));
    await tester.tap(find.text('查看并恢复'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product-recovery-page')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const Key('recover-product-session')),
      220,
    );
    expect(find.byKey(const Key('recover-product-session')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await _openSettingsItem(tester, 'settings-privacy');
    await _tapPrivacyAction(tester, 'privacy-system-settings');
    expect(tester.takeException(), isNull);
    expect(system.openSettingsCount, 1);
  });

  testWidgets('omits diagnostics when no internal route is injected', (
    tester,
  ) async {
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('open-diagnostics')), findsNothing);
    expect(find.text('开发者控制台'), findsNothing);
  });

  testWidgets('opens diagnostics only when an internal route is injected', (
    tester,
  ) async {
    await tester.pumpWidget(
      _testApp(
        _FakeSessionRepository(),
        _FakeCaptureGateway(),
        diagnosticsBuilder: (_) =>
            const Scaffold(body: Center(child: Text('内部诊断占位页'))),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('open-diagnostics')),
      220,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-diagnostics')));
    await tester.pumpAndSettle();

    expect(find.text('内部诊断占位页'), findsOneWidget);
  });

  testWidgets('renames, exports before deletion, and then deletes atomically', (
    tester,
  ) async {
    final repository = _FakeSessionRepository();
    final experience = _FakeSessionExperienceGateway();
    await tester.pumpWidget(
      _testApp(repository, _FakeCaptureGateway(), experience: experience),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();

    await _tapDetailMenuAction(tester, const Key('rename-product-session'));
    await tester.enterText(
      find.byKey(const Key('rename-product-session-input')),
      '新版现场访谈',
    );
    await tester.tap(find.byKey(const Key('save-product-session-name')));
    await tester.pumpAndSettle();
    expect(repository.renameCount, 1);
    expect(find.text('新版现场访谈'), findsWidgets);

    await _tapDetailMenuAction(tester, const Key('delete-product-session'));
    expect(find.text('彻底删除这条记录？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('export-before-product-delete')));
    await tester.pumpAndSettle();
    expect(experience.exportCount, 1);
    expect(repository.deleteCount, 0);
    expect(find.text('分享与导出'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await _tapDetailMenuAction(tester, const Key('delete-product-session'));
    await tester.tap(find.byKey(const Key('confirm-product-delete')));
    await tester.pumpAndSettle();
    expect(repository.deleteCount, 1);
    expect(find.byKey(const Key('product-session-detail')), findsNothing);
    expect(find.text('新版现场访谈'), findsNothing);
  });

  testWidgets('preserves rename input when the native write fails', (
    tester,
  ) async {
    final repository = _FakeSessionRepository(failRename: true);
    await tester.pumpWidget(_testApp(repository, _FakeCaptureGateway()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('rename-product-session'));
    await tester.enterText(
      find.byKey(const Key('rename-product-session-input')),
      '不会丢失的名称',
    );
    await tester.tap(find.byKey(const Key('save-product-session-name')));
    await tester.pumpAndSettle();

    expect(find.text('名称未修改，输入内容已保留；请重试。'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const Key('rename-product-session-input')),
          )
          .controller
          ?.text,
      '不会丢失的名称',
    );
  });

  testWidgets('keeps the session when permanent deletion fails', (
    tester,
  ) async {
    final repository = _FakeSessionRepository(failDelete: true);
    await tester.pumpWidget(_testApp(repository, _FakeCaptureGateway()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('product-session-session_2')));
    await tester.pumpAndSettle();
    await _tapDetailMenuAction(tester, const Key('delete-product-session'));
    await tester.tap(find.byKey(const Key('confirm-product-delete')));
    await tester.pumpAndSettle();

    expect(repository.deleteCount, 1);
    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(find.text('删除未完成，请重试。'), findsOneWidget);
    expect(
      repository.items.any((item) => item.sessionId == 'session_2'),
      isTrue,
    );
  });

  testWidgets(
    'About shows the version and restores settings after offline licenses',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 640);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _testApp(_FakeSessionRepository(), _FakeCaptureGateway()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      final about = find.byKey(const Key('settings-about'));
      await tester.scrollUntilVisible(about.hitTestable(), 200);
      final settingsScroll = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byKey(const PageStorageKey('product-settings')),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      final positionBefore = settingsScroll.pixels;
      expect(positionBefore, greaterThan(0));
      expect(
        find.descendant(of: about, matching: find.text('v1.0.0')),
        findsOneWidget,
      );
      await tester.tap(about);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-about-page')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('about-version')),
          matching: find.text('v1.0.0'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('open-licenses')));
      await tester.pumpAndSettle();
      expect(find.byType(LicensePage), findsOneWidget);
      expect(find.textContaining('Logo © 2026 hohu.org.'), findsOneWidget);
      await tester.tap(find.byType(BackButton).hitTestable());
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('open-licenses')).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.byType(BackButton).hitTestable());
      await tester.pumpAndSettle();
      expect(about.hitTestable(), findsOneWidget);
      expect(settingsScroll.pixels, closeTo(positionBefore, 0.5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('appearance switches the app in place and follows iOS again', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 34);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final preference = _MemoryAppearance();
    await tester.pumpWidget(
      MomentAIApp(
        bridge: NativePoCBridge(),
        sessionRepository: _FakeSessionRepository(),
        captureGateway: _FakeCaptureGateway(),
        systemGateway: _FakeProductSystemGateway(),
        appearancePreference: preference,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(NavigationDestination).last);
    await tester.pumpAndSettle();
    final row = find.byKey(const Key('settings-appearance'));
    Brightness brightness() => Theme.of(tester.element(row)).brightness;
    Future<void> choose(ThemeMode mode) async {
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('appearance-${mode.name}')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        mode,
      );
      expect(row.hitTestable(), findsOneWidget);
      final layer = tester.binding.renderViews.single.debugLayer!;
      final status = layer.find<SystemUiOverlayStyle>(const Offset(195, 20));
      final navigation = layer.find<SystemUiOverlayStyle>(
        const Offset(195, 827),
      );
      final icons = brightness() == Brightness.dark
          ? Brightness.light
          : Brightness.dark;
      expect(status?.statusBarBrightness, brightness());
      expect(status?.statusBarIconBrightness, icons);
      expect(navigation?.systemNavigationBarIconBrightness, icons);
    }

    await choose(ThemeMode.dark);
    expect(brightness(), Brightness.dark);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await choose(ThemeMode.light);
    expect(brightness(), Brightness.light);
    await choose(ThemeMode.system);
    expect(brightness(), Brightness.dark);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
  });

  for (final (width, language) in [(390, 'zh'), (320, 'zh'), (402, 'en')]) {
    testWidgets(
      'privacy page shows both device states without prompting at ${width}px',
      (tester) async {
        setApplicationLanguage(language);
        addTearDown(() => setApplicationLanguage('zh'));
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 844,
        );
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final system = _FakeProductSystemGateway(
          microphonePermission: ProductPermissionStatus.authorized,
          cameraPermission: ProductPermissionStatus.notDetermined,
        );
        final capture = _FakeCaptureGateway();
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(),
              capture,
              system: system,
              theme: privacyOutput == null
                  ? null
                  : acceptanceTheme(buildProductTheme()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _openSettingsItem(tester, 'settings-privacy');
        expect(
          find.byKey(const Key('privacy-permissions-page')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('product-microphone-permission')),
            matching: find.text(l10n.allowed),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('product-camera-permission')),
          findsOneWidget,
        );
        expect(system.requestedPermissions, isEmpty);
        expect(capture.startTitles, isEmpty);
        expect(capture.cameraCount, 0);
        if (privacyOutput != null) {
          await saveAcceptanceFrame(tester, privacyOutput, width, 'overview');
        }
        system.microphonePermission = ProductPermissionStatus.unknown;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('privacy-retry')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('product-camera-permission')),
            matching: find.text(l10n.askWhenUsed),
          ),
          findsOneWidget,
        );
        if (privacyOutput != null) {
          await saveAcceptanceFrame(tester, privacyOutput, width, 'unknown');
        }
        final data = find.text(l10n.recordingsAreSavedOnThisDeviceBy);
        await tester.scrollUntilVisible(data, 160);
        await tester.ensureVisible(
          find.text(l10n.informParticipantsAndObtainConsentBeforeRecording),
        );
        final context = find.text(l10n.privacyAiContext);
        await tester.ensureVisible(context);
        await tester.pumpAndSettle();
        expect(context.hitTestable(), findsOneWidget);
        expect(
          l10n.privacyAiContext,
          contains(language == 'zh' ? '6 轮' : '6 recent exchanges'),
        );
        final switching = find.text(l10n.privacyModelSwitch);
        await tester.ensureVisible(switching);
        await tester.pumpAndSettle();
        expect(switching.hitTestable(), findsOneWidget);
        expect(
          l10n.privacyModelSwitch,
          contains(language == 'zh' ? '云端' : 'cloud'),
        );
        expect(
          l10n.privacyModelSwitch,
          contains(language == 'zh' ? '新建对话' : 'new conversation'),
        );
        if (privacyOutput != null) {
          await saveAcceptanceFrame(tester, privacyOutput, width, 'data');
        }
        expect(system.requestedPermissions, isEmpty);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings-privacy')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'home denied microphone opens privacy and returns without recording',
    (tester) async {
      final capture = _FakeCaptureGateway();
      final system = _FakeProductSystemGateway(
        microphonePermission: ProductPermissionStatus.denied,
      );
      await tester.pumpWidget(
        _testApp(_FakeSessionRepository(), capture, system: system),
      );
      await tester.pumpAndSettle();
      final record = find.byKey(const Key('product-primary-action'));
      await tester.tap(record);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.viewPermissions));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('privacy-permissions-page')), findsOneWidget);
      expect(system.openSettingsCount, 0);
      await _tapPrivacyAction(tester, 'privacy-system-settings');
      expect(system.openSettingsCount, 1);
      system.microphonePermission = ProductPermissionStatus.authorized;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('product-microphone-permission')),
          matching: find.text(l10n.allowed),
        ),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(record.hitTestable(), findsOneWidget);
      expect(capture.startTitles, isEmpty);
      await tester.tap(record);
      await tester.pumpAndSettle();
      expect(capture.startTitles, hasLength(1));
      expect(system.requestedPermissions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('privacy retry reads device state without requesting access', (
    tester,
  ) async {
    final system = _FakeProductSystemGateway()
      ..overviewError = StateError('offline');
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway(), system: system),
    );
    await tester.pumpAndSettle();
    await _openSettingsItem(tester, 'settings-privacy');
    system.overviewError = null;
    system.cameraPermission = ProductPermissionStatus.unavailable;
    await _tapPrivacyAction(tester, 'privacy-retry');
    expect(find.byKey(const Key('privacy-retry')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('product-camera-permission')),
        matching: find.text(l10n.unavailable),
      ),
      findsOneWidget,
    );
    expect(system.requestedPermissions, isEmpty);
    expect(system.openSettingsCount, 0);
  });

  testWidgets('privacy remains usable when system settings fail to open', (
    tester,
  ) async {
    final system = _FakeProductSystemGateway(
      cameraPermission: ProductPermissionStatus.denied,
    )..openSettingsError = StateError('unavailable');
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway(), system: system),
    );
    await tester.pumpAndSettle();
    await _openSettingsItem(tester, 'settings-privacy');
    await _tapPrivacyAction(tester, 'privacy-system-settings');
    expect(find.text(l10n.couldNotOpenSystemSettingsTryAgain), findsOneWidget);
    expect(find.byKey(const Key('privacy-permissions-page')), findsOneWidget);
    system.openSettingsError = null;
    await _tapPrivacyAction(tester, 'privacy-system-settings');
    expect(system.openSettingsCount, 2);
    expect(system.requestedPermissions, isEmpty);
  });

  testWidgets(
    'permission read failure ends loading and can recover on resume',
    (tester) async {
      final system = _FakeProductSystemGateway()
        ..overviewError = StateError('native unavailable');
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          system: system,
        ),
      );
      await tester.pumpAndSettle();
      await _openSettingsItem(tester, 'settings-privacy');
      expect(find.text('读取失败'), findsNWidgets(2));
      expect(find.text('正在读取系统状态'), findsNothing);
      system.overviewError = null;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('已允许'), findsNWidgets(2));
      expect(find.text('读取失败'), findsNothing);
    },
  );

  testWidgets(
    'Android requests only the selected permission and refreshes the result',
    (tester) async {
      final system = _FakeProductSystemGateway(
        microphonePermission: ProductPermissionStatus.notGranted,
        cameraPermission: ProductPermissionStatus.notGranted,
      );
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          system: system,
        ),
      );
      await tester.pumpAndSettle();
      await _openSettingsItem(tester, 'settings-privacy');
      expect(find.text('授权'), findsNWidgets(2));
      expect(system.requestedPermissions, isEmpty);
      expect(system.openSettingsCount, 0);
      await tester.tap(find.byKey(const Key('product-microphone-permission')));
      await tester.pumpAndSettle();
      expect(system.openSettingsCount, 0);
      expect(system.requestedPermissions, [ProductPermission.microphone]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      system.microphonePermission = ProductPermissionStatus.authorized;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('已允许'), findsOneWidget);
      expect(find.text('授权'), findsOneWidget);
    },
  );

  testWidgets(
    'permission request prevents duplicate prompts and handles denial',
    (tester) async {
      final completion = Completer<void>();
      final system =
          _FakeProductSystemGateway(
              microphonePermission: ProductPermissionStatus.notGranted,
              cameraPermission: ProductPermissionStatus.notGranted,
            )
            ..requestOutcome = ProductPermissionStatus.denied
            ..requestCompletion = completion.future;
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          system: system,
        ),
      );
      await tester.pumpAndSettle();
      await _openSettingsItem(tester, 'settings-privacy');
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('product-camera-permission'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('product-camera-permission')));
      await tester.pump();
      expect(find.text(l10n.waitingForPermission), findsOneWidget);
      await tester.tap(find.byKey(const Key('product-microphone-permission')));
      expect(system.requestedPermissions, [ProductPermission.camera]);
      completion.complete();
      await tester.pumpAndSettle();
      expect(find.text(l10n.denied), findsOneWidget);
      expect(find.text(l10n.allowAccess), findsOneWidget);
      await _tapPrivacyAction(tester, 'privacy-system-settings');
      expect(system.openSettingsCount, 1);
      expect(system.requestedPermissions, [ProductPermission.camera]);
    },
  );

  testWidgets('permission request cancellation allows a later retry', (
    tester,
  ) async {
    final system = _FakeProductSystemGateway(
      microphonePermission: ProductPermissionStatus.notGranted,
    )..requestCompletion = Future<void>.value();
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway(), system: system),
    );
    await tester.pumpAndSettle();
    await _openSettingsItem(tester, 'settings-privacy');
    final completion = Completer<void>();
    system.requestCompletion = completion.future;
    await tester.tap(find.byKey(const Key('product-microphone-permission')));
    await tester.pump();
    completion.completeError(PlatformException(code: 'permission_cancelled'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法申请权限，请稍后重试。'), findsOneWidget);
    expect(find.text('等待授权'), findsNothing);
    system.requestCompletion = null;
    await tester.tap(find.byKey(const Key('product-microphone-permission')));
    await tester.pumpAndSettle();
    expect(system.requestedPermissions.length, 2);
    expect(find.text('授权'), findsNothing);
  });

  testWidgets('shows real permissions and opens iOS settings when denied', (
    tester,
  ) async {
    final system = _FakeProductSystemGateway(
      microphonePermission: ProductPermissionStatus.denied,
      cameraPermission: ProductPermissionStatus.restricted,
    );
    await tester.pumpWidget(
      _testApp(_FakeSessionRepository(), _FakeCaptureGateway(), system: system),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('product-model-version')).hitTestable(),
      220,
    );
    expect(find.text('普通话 · 均衡'), findsOneWidget);
    await tester.tap(find.byKey(const Key('product-model-version')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('local-models-page')), findsOneWidget);
    expect(
      find.text(l10n.modelCenterIsNotConnectedRecordingsAnd),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _openSettingsItem(tester, 'settings-privacy');
    expect(find.text(l10n.denied), findsOneWidget);
    expect(find.text(l10n.restrictedByDevice), findsOneWidget);
    await _tapPrivacyAction(tester, 'privacy-system-settings');
    expect(system.openSettingsCount, 1);
  });

  for (final width in [402, 320]) {
    testWidgets(
      'model center separates the on-device default from Bailian at $width',
      (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        final speech = BailianSettings();
        await speech.save(
          useCloud: true,
          updated: BailianConnection(
            Uri.parse(defaultBailianEndpoint),
            'fixture-only',
          ),
        );
        final target = speech.connection!;
        await speech.rememberRecordingConsent(target);
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('momentai-model-default-'),
        ))!;
        addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
        final models = _modelCenterForWidget(root)
          ..attachRuntimeSwitcher(_WidgetModelSwitcher());
        addTearDown(models.dispose);
        await tester.runAsync(() => models.download(balancedRealtimeModelId));
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(
          width.toDouble(),
          width == 320 ? 640 : 874,
        );
        tester.platformDispatcher.textScaleFactorTestValue = width == 320
            ? 1.5
            : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final theme = buildProductTheme(
          brightness: width == 320 ? Brightness.dark : Brightness.light,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: acceptanceRenderBoundary,
            child: _testApp(
              _FakeSessionRepository(),
              _FakeCaptureGateway(),
              bailian: BailianRecording(NativePoCBridge(), speech),
              localModelManager: models,
              theme: bailianOutput == null ? theme : acceptanceTheme(theme),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _openSettingsItem(tester, 'product-model-version');
        Finder inModel(String id, String label) => find.descendant(
          of: find.byKey(Key('local-model-$id')),
          matching: find.text(label),
        );
        expect(find.text(l10n.localModelsCloudHint), findsOneWidget);
        expect(inModel(lightweightRealtimeModelId, '本机默认'), findsOneWidget);
        expect(inModel(balancedRealtimeModelId, '已安装'), findsOneWidget);
        expect(find.text(l10n.inUse), findsNothing);
        if (bailianOutput != null) {
          await saveAcceptanceFrame(
            tester,
            bailianOutput,
            width,
            'cloud-default',
          );
        }

        final setDefault = inModel(balancedRealtimeModelId, '设为本机默认');
        await tester.ensureVisible(setDefault);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(setDefault);
          for (
            var i = 0;
            i < 100 &&
                models.snapshot.activeRealtimeModelId !=
                    balancedRealtimeModelId;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });
        await tester.pumpAndSettle();
        expect(inModel(balancedRealtimeModelId, '本机默认'), findsOneWidget);
        expect(find.text(l10n.inUse), findsNothing);
        expect(speech.enabled, isTrue);
        expect(target.matches(speech.connection), isTrue);
        expect(speech.hasRememberedConsent, isTrue);

        // A saved connection by itself must not hide the active on-device model.
        await speech.save(useCloud: false);
        await tester.pumpAndSettle();
        expect(target.matches(speech.connection), isTrue);
        expect(inModel(balancedRealtimeModelId, '使用中'), findsOneWidget);
        expect(find.text(l10n.onDeviceDefault), findsNothing);
        expect(find.text(l10n.localModelsCloudHint), findsNothing);
        if (bailianOutput != null) {
          await saveAcceptanceFrame(
            tester,
            bailianOutput,
            width,
            'local-default',
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'model center downloads, installs and safely switches realtime model',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final modelRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('momentai-model-widget-'),
      ))!;
      addTearDown(
        () => tester.runAsync(() => modelRoot.delete(recursive: true)),
      );
      final switcher = _WidgetModelSwitcher();
      final models = _modelCenterForWidget(modelRoot)
        ..attachRuntimeSwitcher(switcher);
      await tester.runAsync(models.initialize);
      await tester.runAsync(models.dismissRefinementSuggestion);
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          localModelManager: models,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('设置').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.scrollUntilVisible(
        find.byKey(const Key('product-model-version')),
        220,
      );
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('product-model-version'))),
        alignment: .5,
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('product-model-version')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final refinementCard = find.byKey(
        const Key('local-model-$senseVoiceRefinementModelId'),
      );
      await tester.scrollUntilVisible(refinementCard, 220);
      expect(find.text(l10n.postAsrGroup), findsOneWidget);
      expect(find.text(l10n.multilingualRefinement), findsOneWidget);
      expect(find.textContaining('SenseVoice Small · 本地运行'), findsOneWidget);
      final balancedButton = find.byKey(
        const Key('primary-model-$balancedRealtimeModelId'),
      );
      await tester.scrollUntilVisible(balancedButton, 260);
      await tester.ensureVisible(balancedButton);
      await tester.pump();
      await tester.tap(balancedButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('下载后将校验'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() => models.download(balancedRealtimeModelId));
      await tester.pump();
      expect(tester.widget<TextButton>(balancedButton).onPressed, isNotNull);
      expect(find.text('设为本机默认'), findsOneWidget);

      expect(find.byKey(const Key('switch-realtime-model')), findsNothing);
      await tester.runAsync(() async {
        await tester.tap(balancedButton);
        for (
          var i = 0;
          i < 100 &&
              models.snapshot.activeRealtimeModelId != balancedRealtimeModelId;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.fling(
        find.byKey(const Key('local-models-page')),
        const Offset(0, 1200),
        2000,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.descendant(
          of: find.byKey(const Key('local-model-$balancedRealtimeModelId')),
          matching: find.text(l10n.inUse),
        ),
        findsOneWidget,
      );
      expect(
        models.snapshot.stateFor(balancedRealtimeModelId)?.phase,
        LocalModelInstallPhase.active,
      );

      final balancedActions = find.byKey(
        const Key('model-actions-$balancedRealtimeModelId'),
      );
      await tester.scrollUntilVisible(balancedActions.hitTestable(), 220);
      await tester.tap(balancedActions);
      await tester.pumpAndSettle();
      expect(find.textContaining('请先更换本机默认模型'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      final lightweightButton = find.byKey(
        const Key('primary-model-$lightweightRealtimeModelId'),
      );
      await tester.scrollUntilVisible(lightweightButton, -260);
      await tester.ensureVisible(lightweightButton);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(lightweightButton);
        for (
          var i = 0;
          i < 100 &&
              models.snapshot.activeRealtimeModelId !=
                  lightweightRealtimeModelId;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();
      expect(switcher.modelIds, contains(lightweightRealtimeModelId));
      expect(models.snapshot.activeRealtimeModelId, lightweightRealtimeModelId);

      await tester.scrollUntilVisible(balancedActions, 240);
      await tester.ensureVisible(balancedActions);
      await tester.pumpAndSettle();
      await tester.tap(balancedActions);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除模型'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('confirm-model-remove-$balancedRealtimeModelId')),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => models.remove(balancedRealtimeModelId));
      await tester.pumpAndSettle();
      expect(
        models.snapshot.stateFor(balancedRealtimeModelId)?.phase,
        LocalModelInstallPhase.unavailable,
      );
    },
  );

  testWidgets(
    'model center reports missing files for the selected model after restart',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('momentai-selected-files-'),
      ))!;
      addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
      final initial = _modelCenterForWidget(root)
        ..attachRuntimeSwitcher(_WidgetModelSwitcher());
      final restored = _modelCenterForWidget(root);
      addTearDown(initial.dispose);
      addTearDown(restored.dispose);
      await tester.runAsync(() async {
        await initial.download(balancedRealtimeModelId);
        await initial.activateRealtime(balancedRealtimeModelId);
        await Directory(
          '${root.path}/installed/$balancedRealtimeModelId',
        ).delete(recursive: true);
        await restored.initialize();
      });
      await tester.pumpWidget(
        _testApp(
          _FakeSessionRepository(),
          _FakeCaptureGateway(),
          localModelManager: restored,
        ),
      );
      await tester.pumpAndSettle();
      await _openSettingsItem(tester, 'product-model-version');
      final selected = find.byKey(const Key('current-local-model'));
      expect(
        find.descendant(of: selected, matching: find.text('本机默认模型：普通话 · 均衡')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: selected,
          matching: find.text(l10n.localModelFilesUnavailable),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: selected,
          matching: find.text(l10n.localModelVerifiedOffline),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'an unfinished optional refinement download does not block recording',
    (tester) async {
      final modelRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('momentai-model-suggestion-'),
      ))!;
      addTearDown(
        () => tester.runAsync(() => modelRoot.delete(recursive: true)),
      );
      final models = _modelCenterForWidget(modelRoot)
        ..attachRuntimeSwitcher(_WidgetModelSwitcher());
      final partial = File(
        '${modelRoot.path}/downloads/'
        '$senseVoiceRefinementModelId-test-v1.tar.bz2.part',
      );
      await tester.runAsync(() async {
        await partial.parent.create(recursive: true);
        await partial.writeAsBytes(const [9, 8], flush: true);
      });
      await tester.runAsync(models.initialize);
      final capture = _FakeCaptureGateway();
      await tester.pumpWidget(
        _testApp(_FakeSessionRepository(), capture, localModelManager: models),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(models.snapshot.initialized, isTrue);
      expect(models.snapshot.shouldSuggestRefinementDownload, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.byKey(const Key('home-record')));
      // File reads complete on the host event loop. Deliver their callbacks
      // and the resulting UI microtasks until the actual recorder starts.
      for (
        var attempt = 0;
        attempt < 100 && capture.startTitles.isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('product-capture-duration')), findsOneWidget);
      expect(capture.startTitles, hasLength(1));
      expect(capture.current.recordingOnly, isFalse);
      expect(await tester.runAsync(partial.exists), isTrue);
    },
  );

  test('model operations block new recording and recovery mutation', () async {
    final capture = _FakeCaptureGateway();
    final coordinator = AppCoordinator(
      captureGateway: capture,
      sessionRepository: _FakeSessionRepository(),
      systemGateway: _FakeProductSystemGateway(),
      modelOperationActive: () => true,
    );
    addTearDown(coordinator.dispose);

    await expectLater(
      coordinator.startRecording('不应开始'),
      throwsA(isA<StateError>()),
    );
    expect(capture.startTitles, isEmpty);
    await expectLater(
      coordinator.recoverSession(
        const RecoveryCandidate(
          sessionId: 'blocked',
          directory: '/tmp/blocked',
          state: 'recording',
          committedMs: 0,
          rpoMs: 0,
          rpoPass: true,
        ),
      ),
      throwsA(isA<StateError>()),
    );
    expect(capture.recoverCount, 0);
  });

  for (final (damaged, known, partial) in [
    (false, true, false),
    (true, false, false),
    (false, false, false),
    (false, false, true),
  ]) {
    testWidgets(
      'recovery opens details and only transcribes readable audio (damaged=$damaged, known=$known, partial=$partial)',
      (tester) async {
        final candidate = RecoveryCandidate(
          sessionId: 'session_recovered',
          directory: '/tmp/session_recovered',
          state: 'recording',
          committedMs: 12000,
          rpoMs: known ? 1200 : 0,
          rpoKnown: known,
          rpoHasGap: partial,
          rpoPass: known,
          title: '待恢复访谈',
          imageCommittedCount: 2,
          imagePendingCount: 1,
        );
        final recovered = _summary(
          id: 'session_recovered',
          title: '待恢复访谈',
          startedAt: DateTime(2026, 8, 17, 20),
          durationMs: damaged ? 0 : 12000,
          status: damaged
              ? SessionStatus.completedWithGaps
              : SessionStatus.completed,
          imageCount: 2,
        );
        final repository = _FakeSessionRepository(initialItems: [recovered]);
        final capture = _FakeCaptureGateway(
          recoveryScans: [
            [candidate],
            [candidate],
            [],
          ],
          recoveryOutcome: RecoveryOutcome(
            sessionId: 'session_recovered',
            directory: '/tmp/session_recovered',
            state: damaged || partial ? 'completed_with_gaps' : 'completed',
            committedMs: damaged ? 0 : 12000,
            observedMs: 12000,
            rpoMs: 0,
            rpoPass: known,
            rpoKnown: known,
            rpoHasGap: partial,
            quarantinedFiles: 0,
            corruptChunks: damaged ? 2 : 0,
            discardedSamples: 0,
            imageCommittedCount: 2,
            imageFailedCount: 0,
            capturePendingCount: 0,
          ),
        );
        final experience = _FakeSessionExperienceGateway();
        await tester.pumpWidget(
          _testApp(repository, capture, experience: experience),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('查看并恢复'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('product-recovery-page')), findsOneWidget);
        expect(find.text('最大可能缺口'), findsOneWidget);
        expect(
          find.text(
            known
                ? l10n.aboutSec('1.2')
                : partial
                ? l10n.recoveryConfirmedGapUnknown
                : l10n.unknownCheckAfterRecovery,
          ),
          findsOneWidget,
        );
        expect(find.text('1 张'), findsOneWidget);
        await tester.tap(find.byKey(const Key('recover-product-session')));
        await tester.pumpAndSettle();

        expect(capture.recoverCount, 1);
        expect(experience.recoveryTranscriptionCount, damaged ? 0 : 1);
        expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
        expect(
          find.textContaining(
            damaged
                ? l10n.recoveryNoPlayableAudio
                : partial
                ? l10n.recoveryCompleteGapsConfirmed
                : known
                ? l10n.recoveryCompleteOriginalContentIsContinuous
                : l10n.recoveryCompleteRecordingEndedUnexpectedly,
          ),
          findsOneWidget,
        );
        if (!known && !damaged) {
          expect(
            find.textContaining(
              partial
                  ? l10n.theLengthOfTheUnsavedEndingIs
                  : l10n.recoveryEndingUnverified,
            ),
            findsOneWidget,
          );
          expect(find.textContaining(l10n.finalGapMs('0')), findsNothing);
          expect(
            find.textContaining(
              l10n.recoveryCompleteOriginalContentIsContinuous,
            ),
            findsNothing,
          );
        }
      },
    );
  }
  testWidgets('revalidates a recovery candidate before mutating native data', (
    tester,
  ) async {
    const staleCandidate = RecoveryCandidate(
      sessionId: 'session_stale',
      directory: '/tmp/session_stale',
      state: 'recording',
      committedMs: 1000,
      rpoMs: 0,
      rpoPass: true,
    );
    final capture = _FakeCaptureGateway(
      recoveryScans: [
        const [staleCandidate],
        const [],
      ],
    );
    final coordinator = AppCoordinator(
      captureGateway: capture,
      sessionRepository: _FakeSessionRepository(),
      systemGateway: _FakeProductSystemGateway(),
    );
    addTearDown(coordinator.dispose);

    await coordinator.initialize();
    expect(coordinator.recoveryCandidates, const [staleCandidate]);

    await expectLater(
      coordinator.recoverSession(staleCandidate),
      throwsA(isA<StateError>()),
    );
    expect(capture.recoverCount, 0);
    expect(coordinator.recoveryCandidates, isEmpty);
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

Future<void> _tapDetailMenuAction(WidgetTester tester, Key actionKey) async {
  await tester.tap(find.byKey(const Key('product-session-actions')));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(actionKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(actionKey));
  await tester.pumpAndSettle();
}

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

AiCredentialCatalog _postRecordingCatalog(String id) => AiCredentialCatalog(
  services: [
    AiServiceCredentials(
      AiServiceProfile(
        id: id,
        name: id == 'first' ? '访谈助手' : '备用服务',
        apiKind: AiApiKind.openAiCompatible,
        baseUrl: 'https://example.com/v1',
        models: [
          AiModelProfile(id: 'model', name: '摘要模型', modelId: 'test-model'),
        ],
      ),
      'key',
    ),
  ],
  defaultSummaryServiceId: id,
  defaultSummaryModelId: 'model',
);

class _TestPostPreference extends PostLanguagePreference {
  @override
  Future<PostLanguage> read() async => PostLanguage.auto;
}

class _UnusedProvider extends Fake implements AiProvider {}

class _InterviewAiProvider implements AiProvider {
  _InterviewAiProvider(this.answers, {this.gate});
  final Completer<void>? gate;
  final Iterator<String> answers;
  String lastPayload = '';
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation,
  ) async* {
    lastPayload = messages.map((m) => m.content).join('\n');
    if (!answers.moveNext()) throw StateError('Unexpected extra question');
    await gate?.future;
    cancellation.check();
    yield AiStreamEvent(text: answers.current);
    yield const AiStreamEvent(finished: true);
  }
}

class _ShellCredentials extends Fake implements AiCredentialStore {
  _ShellCredentials([this.catalog]);
  AiCredentialCatalog? catalog;
  @override
  Future<AiCredentialCatalog> read() async =>
      catalog ?? AiCredentialCatalog.empty();
}

class _ShellAiDocument implements AiDocumentStore {
  AiDocument? last;
  @override
  Future<AiDocument> read(String sessionId) async =>
      last ?? AiDocument(sessionId, []);
  @override
  Future<void> save(AiDocument value) async => last = value;
}

class _SlowPost extends _MemoryPostAi {
  final gate = Completer<void>();
  @override
  Future<void> initialize() => gate.future;
}

class _MemoryPostAi extends PostRecordingAiPreference {
  @override
  bool automatic = false;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> setAutomatic(bool value) async {
    automatic = value;
    notifyListeners();
  }
}

class _MemoryAppearance extends AppearancePreference {
  @override
  ThemeMode mode = ThemeMode.system;
  @override
  Future<void> select(ThemeMode value) async {
    mode = value;
    notifyListeners();
  }
}

Widget _testApp(
  SessionRepository repository,
  CaptureGateway capture, {
  SessionExperienceGateway? experience,
  ProductSystemGateway? system,
  WidgetBuilder? diagnosticsBuilder,
  SessionTransferGateway? transfer,
  LocalModelManager? localModelManager,
  ValueNotifier<bool>? backgroundModelWorkActivity,
  BailianRecording? bailian,
  AiServices? aiServices,
  ThemeData? theme,
  AppearancePreference? appearancePreference,
  PostRecordingAiPreference? postRecordingAiPreference,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  locale: applicationLocale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  theme: theme ?? buildProductTheme(),
  home: MomentAIProductShell(
    appearancePreference: appearancePreference,
    postRecordingAiPreference: postRecordingAiPreference,
    aiServices:
        aiServices ??
        AiServices(
          credentials: _ShellCredentials(),
          provider: _UnusedProvider(),
          documentStore: (_) => _ShellAiDocument(),
          chatDocumentStore: _ShellAiDocument(),
        ),
    bailian: bailian,
    postPreference: _TestPostPreference(),
    captureGateway: capture,
    sessionRepository: repository,
    sessionExperienceGateway: experience ?? _FakeSessionExperienceGateway(),
    systemGateway: system ?? _FakeProductSystemGateway(),
    diagnosticsBuilder: diagnosticsBuilder,
    transferGateway: transfer ?? _FakeTransferGateway(),
    localModelManager: localModelManager,
    backgroundModelWorkActivity: backgroundModelWorkActivity,
  ),
);

Future<void> _startProductCapture(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('product-primary-action')));
  await tester.pumpAndSettle();
}

TimelineItem _captureTranscript(int index) => TimelineItem.fromMap({
  'kind': 'transcript',
  'segmentId': 'capture_transcript_$index',
  'sampleOffset': index * 32000,
  'endSample': (index + 1) * 32000,
  'startMs': index * 2000,
  'endMs': (index + 1) * 2000,
  'text': '这是录音中的第 ${index + 1} 段实时转写内容。',
});

class _FakeTransferGateway implements SessionTransferGateway {
  _FakeTransferGateway({this.repository});
  final _FakeSessionRepository? repository;
  final formats = <SessionShareFormat>[];
  final sharedPlainText = <String>[];
  final sharedSessionIds = <String>[];
  @override
  Future<void> sharePlainText(
    String text, {
    List<String> sessionIds = const [],
  }) async {
    sharedPlainText.add(text);
    sharedSessionIds.addAll(sessionIds);
  }

  Completer<void>? shareGate;
  Completer<void>? readTextGate;
  Completer<void>? commitGate;
  String? lastSessionId;
  String? lastReadingText;
  Object? pickError;
  Object? readTextError;
  int readTextCount = 0;
  final shareText =
      '分享标题\n文字来源：SenseVoice 精修\n⚠️ 已确认缺口\n\n${List.filled(1000, '完整中文段落 🎙️\n').join()}\n随想\n保留最后一句。';
  int commitCount = 0;
  int cancelCount = 0;
  bool? asCopy;

  @override
  Future<void> shareSession(
    String sessionId,
    SessionShareFormat format, {
    String? readingText,
  }) async {
    lastReadingText = readingText;
    lastSessionId = sessionId;
    formats.add(format);
    await shareGate?.future;
  }

  @override
  Future<String> readSessionText(
    String sessionId, {
    String? readingText,
  }) async {
    lastReadingText = readingText;
    lastSessionId = sessionId;
    readTextCount++;
    await readTextGate?.future;
    if (readTextError != null) throw readTextError!;
    return shareText;
  }

  @override
  Future<SessionImportPreview?> pickImport() async {
    if (pickError != null) throw pickError!;
    return SessionImportPreview(
      token: 'checked-token',
      sessionId: 'session_2',
      title: '待导入记录',
      startedAt: DateTime(2026, 8, 31, 21),
      stoppedAt: DateTime(2026, 8, 31, 21, 2, 23),
      durationSamples: 228_853,
      archiveBytes: 800000,
      timelineItemCount: 6,
      hasConfirmedGaps: true,
      conflict: true,
    );
  }

  @override
  Future<SessionSummary> commitImport(
    String token, {
    required bool asCopy,
  }) async {
    expect(token, 'checked-token');
    commitCount++;
    this.asCopy = asCopy;
    await commitGate?.future;
    final session = _summary(
      id: 'session_import_copy',
      title: '导入副本',
      startedAt: DateTime(2026, 8, 31, 21),
      durationMs: 143000,
    );
    repository?.items.add(session);
    return session;
  }

  @override
  Future<void> cancelImport() async {
    cancelCount++;
  }
}

Future<void> _openSettingsItem(WidgetTester tester, String key) async {
  await tester.tap(find.text(l10n.settings).last);
  await tester.pumpAndSettle();
  final row = find.byKey(ValueKey(key));
  final list = find
      .descendant(
        of: find.byKey(const PageStorageKey('product-settings')),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(row.hitTestable(), 160, scrollable: list);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
}

Future<void> _tapPrivacyAction(WidgetTester tester, String key) async {
  final action = find.byKey(ValueKey(key));
  final list = find
      .descendant(
        of: find.byKey(const Key('privacy-permissions-list')),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(action.hitTestable(), 100, scrollable: list);
  await tester.tap(action);
  await tester.pumpAndSettle();
}

Future<void> _tapStorage(WidgetTester tester, String key) async {
  final item = find.byKey(ValueKey(key));
  if (item.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
  }
  await tester.tap(item);
  await tester.pumpAndSettle();
}

class _StorageTestRepository extends _FakeSessionRepository {
  _StorageTestRepository()
    : super(
        initialItems: [
          for (final (index, sample) in _samples.indexed)
            SessionSummary.fromMap({
              'sessionId': 'r${index + 1}',
              'directory': '/memory/r${index + 1}',
              'state': 'completed',
              'title': sample.$1,
              'startedAtWall': DateTime.utc(
                2026,
                11,
                27 - index,
              ).toIso8601String(),
              'durationMs': sample.$2 * 1000,
              'durationSamples': sample.$2 * 16000,
              'isAudioImport': sample.$3,
              'hasTranscriptionGaps': index == 0,
            }),
        ],
      );

  // Vary duration and attachment counts to exercise the storage breakdown.
  static const _samples = [
    ('周五产品访谈', 136, false, 4),
    ('用户访谈 · 第二轮', 1122, true, 23),
    ('通勤时的一个想法', 90, false, 2),
    ('英语练习', 312, false, 7),
    ('项目周会', 1925, true, 38),
  ];
  String? failId;
  bool lowSpace = false;
  bool failStorage = false;

  @override
  Future<void> deleteSession(String sessionId) async {
    if (sessionId == failId) throw StateError('fixture delete failed');
    await super.deleteSession(sessionId);
  }

  @override
  Future<StorageOverview> storageOverview() async {
    if (failStorage) throw StateError('fixture storage read failed');
    const mb = 1024 * 1024;
    final used =
        212 +
        items.fold<int>(
          0,
          (sum, s) =>
              sum + _samples[int.parse(s.sessionId.substring(1)) - 1].$4,
        );
    return StorageOverview(
      appUsedBytes: used * mb,
      availableBytes: lowSpace
          ? 36 * mb
          : (18.4 * 1024 * mb).round() + (286 - used) * mb,
      totalBytes: 128 * 1024 * mb,
      minimumRequiredBytes: 512 * mb,
      canStartRecording: !lowSpace,
      sessionCount: items.length,
    );
  }
}

class _FakeSessionRepository implements SessionRepository {
  _FakeSessionRepository({
    List<SessionSummary>? initialItems,
    this.failRename = false,
    this.failDelete = false,
    this.getSessionGate,
    this.activeSessionStatus = SessionStatus.completed,
    this.activeSessionTranscriptCount = 2,
    this.getSessionFailuresRemaining = 0,
  }) : items =
           initialItems ??
           [
             _summary(
               id: 'session_2',
               title: '现场访谈',
               startedAt: DateTime(2026, 8, 17, 15),
               durationMs: 65000,
               imageCount: 2,
             ),
             _summary(
               id: 'session_1',
               title: '课程笔记',
               startedAt: DateTime(2026, 8, 16, 9),
               durationMs: 125000,
               bookmarkCount: 3,
             ),
           ];

  var listCount = 0;
  final List<SessionSummary> items;
  final bool failRename;
  final bool failDelete;
  final Completer<void>? getSessionGate;
  final SessionStatus activeSessionStatus;
  final int activeSessionTranscriptCount;
  int getSessionFailuresRemaining;
  var renameCount = 0;
  var deleteCount = 0;
  var getSessionCount = 0;

  @override
  Future<void> deleteSession(String sessionId) async {
    deleteCount += 1;
    if (failDelete) throw StateError('delete failed');
    items.removeWhere((session) => session.sessionId == sessionId);
  }

  @override
  Future<SessionSummary> getSession(String sessionId) async {
    getSessionCount += 1;
    await getSessionGate?.future;
    if (getSessionFailuresRemaining > 0) {
      getSessionFailuresRemaining -= 1;
      throw StateError('transient detail read failure');
    }
    if (sessionId == 'session_active' &&
        !items.any((s) => s.sessionId == sessionId)) {
      return _summary(
        id: sessionId,
        title: '产品化录音',
        startedAt: DateTime(2026, 8, 17, 16),
        durationMs: 2000,
        status: activeSessionStatus,
        transcriptCount: activeSessionTranscriptCount,
      );
    }
    return items.singleWhere((session) => session.sessionId == sessionId);
  }

  @override
  Future<List<SessionSummary>> listSessions() async {
    listCount += 1;
    return List.unmodifiable(items);
  }

  @override
  Future<SessionSummary> renameSession(String sessionId, String title) async {
    renameCount += 1;
    if (failRename) throw StateError('rename failed');
    final index = items.indexWhere((item) => item.sessionId == sessionId);
    final current = items[index];
    final renamed = _copySummary(current, title: title.trim());
    items[index] = renamed;
    return renamed;
  }

  @override
  Future<StorageOverview> storageOverview() async => const StorageOverview(
    appUsedBytes: 24 * 1024 * 1024,
    availableBytes: 12 * 1024 * 1024 * 1024,
    totalBytes: 128 * 1024 * 1024 * 1024,
    minimumRequiredBytes: 512 * 1024 * 1024,
    canStartRecording: true,
    sessionCount: 2,
  );

  @override
  Stream<List<SessionSummary>> watchSessions() => const Stream.empty();
}

class _CloudControlCapture extends _FakeCaptureGateway {
  @override
  Future<PoCSnapshot> start({
    required String title,
    bool bailianRealtime = false,
    bool recordingOnly = false,
  }) async {
    await super.start(title: title, bailianRealtime: bailianRealtime);
    setRoute(null, null);
    return current;
  }

  void setRoute(int? stopped, int? local) {
    current = PoCSnapshot.fromMap({
      'state': 'recording',
      'sessionId': 'session_active',
      'directory': '/tmp/session_active',
      'bailianRealtime': true,
      'cloudStoppedAtSample': stopped,
      'localFromSample': local,
      'capturedMs': 2840000,
      'committedMs': 2840000,
      'chunkCount': 2840,
      'asr': {'mode': 'normal'},
    });
    emit(current);
  }
}

class _CloudControlBridge extends Fake
    implements PoCBridge, RecordingCloudControl {
  _CloudControlBridge(this.capture);
  final _CloudControlCapture capture;
  final calls = <bool>[];
  @override
  Future<List<TimelineItem>> timeline(String directory) async => [];
  @override
  Future<void> commitStage1Event(
    String directory, {
    required String type,
    required int sampleOffset,
    Map<String, Object?> payload = const {},
  }) async {}
  @override
  Future<void> stopCloudAudio(
    String sessionId, {
    required bool useLocal,
  }) async {
    expect(sessionId, 'session_active');
    calls.add(useLocal);
    capture.setRoute(45440000, useLocal ? 45440000 : null);
  }
}

class _FakeCaptureGateway implements CaptureGateway {
  _FakeCaptureGateway({
    List<List<RecoveryCandidate>>? recoveryScans,
    this.startState = 'recording',
    this.stopState = 'completed',
    this.recoveryOutcome,
  }) : _recoveryScans = recoveryScans ?? const [];

  final _events = StreamController<PoCSnapshot>.broadcast(sync: true);
  PoCSnapshot current = PoCSnapshot.idle();
  bool startedWithCloud = false;
  final startTitles = <String>[];
  Object? startError;
  final List<List<RecoveryCandidate>> _recoveryScans;
  final String startState;
  final String stopState;
  final RecoveryOutcome? recoveryOutcome;
  var stopCount = 0;
  var recordingPauseCount = 0;
  var recordingResumeCount = 0;
  var recoverCount = 0;
  var scanCount = 0;
  var cameraCount = 0;
  var bookmarkCount = 0;
  final thoughts = <String>[];
  final timelineItems = <TimelineItem>[];

  void emit(PoCSnapshot snapshot) => _events.add(snapshot);

  @override
  Stream<PoCSnapshot> get events => _events.stream;

  @override
  Future<RecoveryOutcome> recover(String directory) async {
    recoverCount += 1;
    return recoveryOutcome ??
        RecoveryOutcome(
          sessionId: directory.split('/').last,
          directory: directory,
          state: 'completed',
          committedMs: 1000,
          observedMs: 1000,
          rpoMs: 0,
          rpoPass: true,
          quarantinedFiles: 0,
          corruptChunks: 0,
          discardedSamples: 0,
          imageCommittedCount: 0,
          imageFailedCount: 0,
          capturePendingCount: 0,
        );
  }

  @override
  Future<Map<Object?, Object?>> openCamera() async {
    cameraCount += 1;
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'captureEvent',
        'eventId': 'evt_image_$cameraCount',
        'type': 'image',
        'captureState': 'committed',
        'sampleOffset': current.committedMs * 16,
        'atMs': current.committedMs,
        'assetPath': 'assets/image_$cameraCount.jpg',
      }),
    );
    return {
      'photoCount': 1,
      'firstMediaMs': current.committedMs,
      'lastMediaMs': current.committedMs,
    };
  }

  @override
  Future<Map<Object?, Object?>> addBookmark() async {
    bookmarkCount += 1;
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'captureEvent',
        'eventId': 'evt_bookmark_$bookmarkCount',
        'type': 'bookmark',
        'captureState': 'committed',
        'sampleOffset': current.committedMs * 16,
        'atMs': current.committedMs,
      }),
    );
    return {
      'eventId': 'evt_bookmark_$bookmarkCount',
      'atMs': current.committedMs,
    };
  }

  @override
  Future<Map<Object?, Object?>> addThought(String text) async {
    thoughts.add(text.trim());
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'captureEvent',
        'eventId': 'evt_thought_${thoughts.length}',
        'type': 'thought',
        'captureState': 'committed',
        'sampleOffset': current.committedMs * 16,
        'atMs': current.committedMs,
        'payload': {'text': text.trim(), 'source': 'user_text'},
      }),
    );
    return {
      'eventId': 'evt_thought_${thoughts.length}',
      'atMs': current.committedMs,
      'text': text.trim(),
    };
  }

  @override
  Future<List<RecoveryCandidate>> scanRecovery() async {
    final index = scanCount;
    scanCount += 1;
    if (index >= _recoveryScans.length) return const [];
    return _recoveryScans[index];
  }

  @override
  Future<PoCSnapshot> snapshot() async => current;

  @override
  Future<List<TimelineItem>> timeline(String directory) async =>
      List.unmodifiable(timelineItems);

  @override
  Future<PoCSnapshot> start({
    required String title,
    bool bailianRealtime = false,
    bool recordingOnly = false,
  }) async {
    startTitles.add(title);
    startedWithCloud = bailianRealtime;
    if (startError != null) throw startError!;
    current = PoCSnapshot(
      state: startState,
      recordingOnly: recordingOnly,
      capturedMs: 2000,
      committedMs: 1800,
      rpoMs: 200,
      chunkCount: 2,
      asrMode: 'normal',
      asrQueueDepth: 0,
      asrDroppedBuffers: 0,
      asrDroppedSamples: 0,
      asrFailedSamples: 0,
      directory: '/tmp/session_active',
      sessionId: 'session_active',
    );
    return current;
  }

  @override
  Future<PoCSnapshot> stop() async {
    stopCount += 1;
    current = PoCSnapshot(
      state: stopState,
      recordingOnly: current.recordingOnly,
      capturedMs: current.capturedMs,
      committedMs: current.capturedMs,
      rpoMs: 0,
      chunkCount: current.chunkCount,
      asrMode: current.asrMode,
      asrQueueDepth: 0,
      asrDroppedBuffers: current.asrDroppedBuffers,
      asrDroppedSamples: current.asrDroppedSamples,
      asrFailedSamples: current.asrFailedSamples,
      directory: current.directory,
      sessionId: current.sessionId,
      event: 'session_stopped',
    );
    return current;
  }

  @override
  Future<PoCSnapshot> pause() async {
    recordingPauseCount += 1;
    current = PoCSnapshot(
      state: 'paused',
      recordingOnly: current.recordingOnly,
      capturedMs: current.capturedMs,
      committedMs: current.capturedMs,
      rpoMs: 0,
      chunkCount: current.chunkCount,
      asrMode: current.asrMode,
      asrQueueDepth: current.asrQueueDepth,
      asrDroppedBuffers: current.asrDroppedBuffers,
      asrDroppedSamples: current.asrDroppedSamples,
      asrFailedSamples: current.asrFailedSamples,
      directory: current.directory,
      sessionId: current.sessionId,
      event: 'user_pause_began',
      userPauseCount: current.userPauseCount + 1,
      totalUserPausedMs: current.totalUserPausedMs,
    );
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'event',
        'type': 'user_pause_began',
        'sampleOffset': current.committedMs * 16,
        'atMs': current.committedMs,
        'payload': const {'pause_id': 'pause_test'},
      }),
    );
    return current;
  }

  @override
  Future<PoCSnapshot> resume() async {
    recordingResumeCount += 1;
    current = PoCSnapshot(
      state: 'recording',
      recordingOnly: current.recordingOnly,
      capturedMs: current.capturedMs,
      committedMs: current.committedMs,
      rpoMs: 0,
      chunkCount: current.chunkCount,
      asrMode: current.asrMode,
      asrQueueDepth: current.asrQueueDepth,
      asrDroppedBuffers: current.asrDroppedBuffers,
      asrDroppedSamples: current.asrDroppedSamples,
      asrFailedSamples: current.asrFailedSamples,
      directory: current.directory,
      sessionId: current.sessionId,
      event: 'user_pause_ended',
      userPauseCount: current.userPauseCount,
      totalUserPausedMs: current.totalUserPausedMs + 1000,
    );
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'event',
        'type': 'user_pause_ended',
        'sampleOffset': current.committedMs * 16,
        'atMs': current.committedMs,
        'payload': const {
          'pause_id': 'pause_test',
          'duration_ms': 1000,
          'end_reason': 'resumed',
        },
      }),
    );
    return current;
  }
}

class _FakeProductSystemGateway implements ProductSystemGateway {
  _FakeProductSystemGateway({
    this.microphonePermission = ProductPermissionStatus.authorized,
    this.cameraPermission = ProductPermissionStatus.authorized,
  });

  ProductPermissionStatus microphonePermission;
  ProductPermissionStatus cameraPermission;
  Object? overviewError;
  var openSettingsCount = 0;
  Object? openSettingsError;
  final requestedPermissions = <ProductPermission>[];
  ProductPermissionStatus requestOutcome = ProductPermissionStatus.authorized;
  Future<void>? requestCompletion;

  @override
  Future<void> requestPermission(ProductPermission permission) async {
    requestedPermissions.add(permission);
    await requestCompletion;
    if (permission == ProductPermission.microphone) {
      microphonePermission = requestOutcome;
    } else {
      cameraPermission = requestOutcome;
    }
  }

  @override
  Future<ProductSystemOverview> overview() async {
    if (overviewError != null) throw overviewError!;
    return ProductSystemOverview(
      microphonePermission: microphonePermission,
      cameraPermission: cameraPermission,
      appVersion: '1.0.0',
      buildNumber: '1',
      modelId: 'sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30',
    );
  }

  @override
  Future<void> openSystemSettings() async {
    openSettingsCount += 1;
    if (openSettingsError != null) throw openSettingsError!;
  }
}

List<TimelineItem> _interviewTimeline() {
  const paragraphs = [
    (0, '我们先从第一次录音说起。那天访谈已经开始，桌上还摊着一张写满批注的流程图。我希望打开手机就能继续听，不必在几个入口之间犹豫。'),
    (
      18,
      '走到第二步时，大家对模型名称的理解有些不同。有人记得服务商，有人只记得自己给它起的名字。我们拍下白板，准备回听这段话时再对照当时的草图。',
    ),
    (32, '这里值得停一下。如果录到一半遇到网络中断，最关心的还是声音有没有留下来。界面上要能看到正在保存，文字缺了哪一段也要找得回来。'),
    (108, '先确认配置流程，再讨论页面细节。下一轮我们再请一位第一次用的人，从开始录音走到回听，把需要解释的地方标出来。'),
  ];
  final rows = [
    for (final (time, text) in paragraphs)
      TimelineItem.fromMap({
        'kind': 'transcript',
        'segmentId': 'speech_$time',
        'sampleOffset': time * 16000,
        'endSample': (time + 10) * 16000,
        'startMs': time * 1000,
        'endMs': (time + 10) * 1000,
        'text': text,
      }),
    TimelineItem.fromMap({
      'kind': 'captureEvent',
      'eventId': 'note_12',
      'type': 'thought',
      'captureState': 'committed',
      'sampleOffset': 192000,
      'atMs': 12000,
      'text': '优先验证首次配置体验',
      'payload': {'text': '优先验证首次配置体验'},
    }),
  ];
  return rows..sort((a, b) => a.sampleOffset.compareTo(b.sampleOffset));
}

class _GapRepairExperience extends _FakeSessionExperienceGateway {
  _GapRepairExperience(List<TimelineItem> rows)
    : super(timeline: rows, playbackDurationMs: 136000);
  final requests = <PostTranscriptionRun>[];
  PostTranscriptionRun? currentRun;
  Completer<void> completion = Completer<void>();
  @override
  PostTranscriptionRun? postRun(String sessionId) => currentRun;
  @override
  Future<void> refineFullText({
    required String sessionId,
    required String directory,
    PostTranscriptionRun? run,
    bool forceRebuild = false,
  }) async {
    final job = currentRun = run!;
    requests.add(job);
    completion = Completer<void>();
    await completion.future;
    currentRun = null;
    job.checkCancelled();
    final gap = job.gap!;
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'event',
        'type': 'bailian_transcription_gap_filled',
        'sampleOffset': gap.start,
        'payload': {
          'fromSample': gap.start,
          'toSample': gap.end,
          'modelId': 'sensevoice',
          'segments': [
            {
              'startSample': gap.start,
              'endSample': gap.end,
              'text': '下周一起核对记录。',
            },
          ],
        },
      }),
    );
  }
}

class _FakeSessionExperienceGateway implements SessionExperienceGateway {
  _FakeSessionExperienceGateway({
    List<TimelineItem>? timeline,
    this.playbackDurationMs = 125000,
    this.refinementSnapshot = const FullTextRefinementSnapshot.unavailable(),
    this.refinementFuture,
    this.transcriptionFinishing = false,
    this.speakerSnapshot = const SpeakerDiarizationSnapshot.unavailable(),
    this.speakerAnalysisFuture,
  }) : timelineItems = timeline ?? _defaultTimeline();

  final _playbackEvents = StreamController<PlaybackSnapshot>.broadcast(
    sync: true,
  );
  final int playbackDurationMs;
  final List<TimelineItem> timelineItems;
  FullTextRefinementSnapshot refinementSnapshot;
  final Future<FullTextRefinementSnapshot>? refinementFuture;
  final Future<SpeakerDiarizationDocument>? speakerAnalysisFuture;
  bool transcriptionFinishing;
  TranscriptionPhase? phaseOverride;

  @override
  TranscriptionPhase transcriptionPhase(String sessionId) =>
      phaseOverride ??
      (transcriptionFinishing
          ? TranscriptionPhase.transcribing
          : TranscriptionPhase.idle);
  SpeakerDiarizationSnapshot speakerSnapshot;
  PlaybackSnapshot current = PlaybackSnapshot.idle();
  var lastPlaybackSample = -1;
  var lastStartSpeed = 1.0;
  int? lastEndSample;
  final List<double> speedUpdates = [];
  var lastAnchorId = '';
  var lastAnchorType = '';
  var pauseCount = 0;
  var resumeCount = 0;
  var seekCount = 0;
  var stopCount = 0;
  var exportCount = 0;
  var shareCount = 0;
  var recoveryTranscriptionCount = 0;
  var manualRefinementCount = 0;
  PostLanguage? lastPostLanguage;
  bool lastRefinementForce = false;
  Completer<void>? manualRefinementGate;
  @override
  PostTranscriptionRun? postRun(String sessionId) => null;

  @override
  Future<void> refineFullText({
    PostTranscriptionRun? run,
    required String sessionId,
    required String directory,
    bool forceRebuild = false,
  }) async {
    manualRefinementCount++;
    lastPostLanguage = run?.language;
    lastRefinementForce = forceRebuild;
    transcriptionFinishing = true;
    phaseOverride = TranscriptionPhase.refining;
    try {
      await manualRefinementGate?.future;
    } finally {
      transcriptionFinishing = false;
      phaseOverride = TranscriptionPhase.idle;
    }
  }

  var speakerAnalysisCount = 0;
  int? lastRequestedSpeakerCount;
  bool lastForceRebuild = false;
  int speakerDeletionCount = 0;
  String? lastSharedPath;

  void emitPlaybackPosition(int positionSample, {String state = 'playing'}) {
    current = _playback(
      state: state,
      directory: current.directory,
      positionSample: positionSample,
      anchorId: current.anchorId,
      anchorType: current.anchorType,
    );
    _playbackEvents.add(current);
  }

  @override
  Stream<PlaybackSnapshot> get playbackEvents => _playbackEvents.stream;

  @override
  bool isTranscriptionFinishing(String sessionId) => transcriptionFinishing;

  @override
  Future<FullTextRefinementSnapshot> fullTextRefinement(
    String directory,
  ) async =>
      refinementFuture == null ? refinementSnapshot : await refinementFuture!;

  @override
  Future<void> recoverTranscription({
    required String sessionId,
    required String directory,
  }) async {
    recoveryTranscriptionCount += 1;
  }

  @override
  Future<List<TimelineItem>> timeline(String directory) async =>
      List.unmodifiable(timelineItems);

  @override
  Future<SpeakerDiarizationSnapshot> speakerDiarization(
    String directory,
  ) async => speakerSnapshot;

  @override
  Future<SpeakerDiarizationDocument> analyzeSpeakers({
    required String sessionId,
    required String directory,
    int? requestedSpeakerCount,
    bool forceRebuild = false,
  }) async {
    speakerAnalysisCount += 1;
    lastRequestedSpeakerCount = requestedSpeakerCount;
    lastForceRebuild = forceRebuild;
    final provided = speakerAnalysisFuture;
    final document = provided == null
        ? _speakerDocument(
            sessionId: sessionId,
            requestedSpeakerCount: requestedSpeakerCount,
          )
        : await provided;
    speakerSnapshot = SpeakerDiarizationSnapshot(
      status: SpeakerDiarizationStatus.ready,
      document: document,
      requestedSpeakerCount: document.requestedSpeakerCount,
    );
    return document;
  }

  SpeakerDiarizationDocument _speakerDocument({
    required String sessionId,
    required int? requestedSpeakerCount,
  }) {
    final count = requestedSpeakerCount ?? 1;
    return SpeakerDiarizationDocument(
      sessionId: sessionId,
      modelId: speakerDiarizationModelId,
      sourceAudioSamples: 2_000_000,
      sampleRate: 16000,
      sourceChunkFingerprint: 'sha256:test',
      createdAt: '2026-09-05T00:00:00Z',
      segments: List.generate(
        count,
        (index) => SpeakerDiarizationSegment(
          speakerId: 'speaker_${index + 1}',
          startSample: index * (2_000_000 ~/ count),
          endSample: (index + 1) * (2_000_000 ~/ count),
        ),
      ),
      processingMs: 10,
      realTimeFactor: 0.1,
      peakRssBytes: 1,
      windowCount: 1,
      requestedSpeakerCount: requestedSpeakerCount,
    );
  }

  @override
  Future<SpeakerDiarizationDocument> editSpeakers(
    String directory, {
    required SpeakerDiarizationDocument expectedDocument,
    required SpeakerEdit edit,
  }) async {
    final document = expectedDocument.applyEdit(edit);
    speakerSnapshot = SpeakerDiarizationSnapshot(
      status: SpeakerDiarizationStatus.ready,
      document: document,
      requestedSpeakerCount: document.requestedSpeakerCount,
    );
    return document;
  }

  @override
  bool cancelSpeakerAnalysis(String directory) => false;

  @override
  Future<void> deleteSpeakerDiarization(String directory) async {
    speakerDeletionCount++;
    speakerSnapshot = const SpeakerDiarizationSnapshot.unavailable();
  }

  @override
  Future<PlaybackSnapshot> startPlayback(
    String directory, {
    required int sampleOffset,
    required String anchorId,
    required String anchorType,
    double speed = 1,
    int? endSample,
    bool playImmediately = true,
  }) async {
    lastStartSpeed = speed;
    lastEndSample = endSample;
    lastPlaybackSample = sampleOffset;
    lastAnchorId = anchorId;
    lastAnchorType = anchorType;
    current = _playback(
      state: playImmediately ? 'playing' : 'paused',
      directory: directory,
      positionSample: sampleOffset,
      anchorId: anchorId,
      anchorType: anchorType,
    );
    return current;
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    speedUpdates.add(speed);
  }

  PlaybackSoundSettings soundSettings = const PlaybackSoundSettings();

  @override
  Future<PlaybackSoundSettings> getPlaybackSound() async => soundSettings;

  @override
  Future<PlaybackSoundSettings> setPlaybackSound(
    PlaybackSoundSettings settings,
  ) async => soundSettings = settings;

  @override
  Future<PlaybackSnapshot> pausePlayback() async {
    pauseCount += 1;
    current = _copyPlayback(state: 'paused');
    return current;
  }

  @override
  Future<PlaybackSnapshot> resumePlayback() async {
    resumeCount += 1;
    current = _copyPlayback(state: 'playing');
    return current;
  }

  @override
  Future<PlaybackSnapshot> seekPlayback(int sampleOffset) async {
    seekCount += 1;
    current = _playback(
      state: current.state,
      directory: current.directory,
      positionSample: sampleOffset,
      anchorId: current.anchorId,
      anchorType: current.anchorType,
    );
    return current;
  }

  @override
  Future<PlaybackSnapshot> stopPlayback() async {
    stopCount += 1;
    current = PlaybackSnapshot.idle();
    return current;
  }

  @override
  Future<SessionExportResult> exportSession(String directory) async {
    exportCount += 1;
    return const SessionExportResult(
      sessionId: 'session_2',
      exportId: 'export_product',
      directory: '/tmp/export_product',
      archivePath: '/tmp/session_2.momentai',
      markdownPath: '/tmp/export_product/session.md',
      jsonPath: '/tmp/export_product/session.json',
      jsonlPath: '/tmp/export_product/timeline.jsonl',
      audioPath: '/tmp/export_product/audio/session.wav',
      manifestPath: '/tmp/export_product/manifest.json',
      audioSamples: 2_000_000,
      durationMs: 125000,
      timelineItemCount: 5,
      transcriptCount: 1,
      imageCount: 1,
      payloadFileCount: 6,
      archiveByteCount: 2 * 1024 * 1024,
      archiveSha256:
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      canonicalTextStatus: 'ready',
      canonicalTextLayer: 'refined',
      refinedTranscriptCount: 1,
    );
  }

  @override
  Future<void> shareExport(String archivePath) async {
    shareCount += 1;
    lastSharedPath = archivePath;
  }

  PlaybackSnapshot _copyPlayback({required String state}) => _playback(
    state: state,
    directory: current.directory,
    positionSample: current.positionSample,
    anchorId: current.anchorId,
    anchorType: current.anchorType,
  );

  PlaybackSnapshot _playback({
    required String state,
    required String directory,
    required int positionSample,
    required String anchorId,
    required String anchorType,
  }) => PlaybackSnapshot(
    state: state,
    sessionId: 'session_2',
    directory: directory,
    sampleRate: 16000,
    positionSample: positionSample,
    durationSamples: playbackDurationMs * 16,
    positionMs: positionSample * 1000 ~/ 16000,
    durationMs: playbackDurationMs,
    anchorId: anchorId,
    anchorType: anchorType,
    peakBufferedBytes: 65536,
    outputPortType: 'Speaker',
    outputPortName: 'Speaker',
    outputVolume: 0.7,
    signalGainDb: 16,
    limiterThreshold: 0.92,
  );

  static List<TimelineItem> _defaultTimeline() => [
    TimelineItem.fromMap({
      'kind': 'event',
      'sequence': 1,
      'type': 'session_started',
      'sampleOffset': 0,
      'atMs': 0,
    }),
    TimelineItem.fromMap({
      'kind': 'transcript',
      'segmentId': 'seg_product_1',
      'sampleOffset': 16000,
      'endSample': 32000,
      'startMs': 1000,
      'endMs': 2000,
      'text': '这是一条产品转写。',
    }),
    TimelineItem.fromMap({
      'kind': 'captureEvent',
      'eventId': 'evt_thought_product',
      'type': 'thought',
      'captureState': 'committed',
      'sampleOffset': 32000,
      'atMs': 2000,
      'text': '这是现场随想。',
      'payload': {'text': '这是现场随想。'},
    }),
    TimelineItem.fromMap({
      'kind': 'captureEvent',
      'eventId': 'evt_bookmark_product',
      'type': 'bookmark',
      'captureState': 'committed',
      'sampleOffset': 48000,
      'atMs': 3000,
    }),
    TimelineItem.fromMap({
      'kind': 'captureEvent',
      'eventId': 'evt_image_product',
      'type': 'image',
      'captureState': 'committed',
      'sampleOffset': 64000,
      'atMs': 4000,
      'assetPath': '/tmp/missing-product-image.jpg',
      'wallTime': '2026-08-17T12:00:04Z',
    }),
  ];
}

SessionSummary _copySummary(SessionSummary source, {required String title}) =>
    SessionSummary(
      sessionId: source.sessionId,
      directory: source.directory,
      title: title,
      status: source.status,
      startedAt: source.startedAt,
      stoppedAt: source.stoppedAt,
      durationSamples: source.durationSamples,
      durationMs: source.durationMs,
      chunkCount: source.chunkCount,
      transcriptCount: source.transcriptCount,
      imageCount: source.imageCount,
      thoughtCount: source.thoughtCount,
      bookmarkCount: source.bookmarkCount,
      recoveryCount: source.recoveryCount,
      hasConfirmedGaps: source.hasConfirmedGaps,
      exportAvailable: source.exportAvailable,
    );

const _commonShareFormats = [
  SessionShareFormat.text,
  SessionShareFormat.markdown,
  SessionShareFormat.audio,
];

SessionSummary _summary({
  required String id,
  required String title,
  required DateTime startedAt,
  required int durationMs,
  int imageCount = 0,
  int transcriptCount = 2,
  int bookmarkCount = 0,
  int thoughtCount = 0,
  bool hasTranscriptionGaps = false,
  String originalAudioName = '',
  SessionStatus status = SessionStatus.completed,
}) => SessionSummary(
  sessionId: id,
  directory: '/tmp/$id',
  title: title,
  isAudioImport: originalAudioName.isNotEmpty,
  originalAudioName: originalAudioName,
  status: status,
  startedAt: startedAt,
  stoppedAt: startedAt.add(Duration(milliseconds: durationMs)),
  durationSamples: durationMs * 16,
  durationMs: durationMs,
  chunkCount: durationMs ~/ 1000,
  transcriptCount: transcriptCount,
  imageCount: imageCount,
  thoughtCount: thoughtCount,
  hasTranscriptionGaps: hasTranscriptionGaps,
  bookmarkCount: bookmarkCount,
  recoveryCount: 0,
  hasConfirmedGaps: status == SessionStatus.completedWithGaps,
  exportAvailable: true,
);

LocalModelManager _modelCenterForWidget(Directory root) {
  final payloads = <String, List<int>>{
    'encoder': [1],
    'decoder': [2],
    'joiner': [3],
    'tokens': [4],
    'model': [5],
  };
  final archive = [9, 8, 7, 6];
  LocalModelFileManifest file(String logicalName) => LocalModelFileManifest(
    logicalName: logicalName,
    archivePath: logicalName,
    assetPath: 'asset/$logicalName',
    byteCount: payloads[logicalName]!.length,
    sha256: sha256.convert(payloads[logicalName]!).toString(),
  );

  final archiveHash = sha256.convert(archive).toString();
  LocalModelManifest downloadable({
    required String id,
    required String name,
    required LocalModelKind kind,
    required List<LocalModelFileManifest> files,
    String? technicalName,
  }) => LocalModelManifest(
    id: id,
    version: 'test-v1',
    name: name,
    description: '测试模型',
    kind: kind,
    languages: const ['普通话'],
    qualityLabel: '测试',
    installedByteCount: files.length,
    minimumMemoryBytes: 1,
    license: 'test',
    technicalName: technicalName,
    downloadSources: [
      LocalModelDownloadSource(
        name: '测试源',
        uri: Uri.parse('https://example.test/$id.tar.bz2'),
      ),
    ],
    archiveByteCount: archive.length,
    archiveSha256: archiveHash,
    files: files,
  );

  return LocalModelManager(
    catalog: [
      LocalModelManifest(
        id: lightweightRealtimeModelId,
        version: 'test-v1',
        name: '普通话 · 轻量',
        description: '测试模型',
        kind: LocalModelKind.realtime,
        languages: const ['普通话'],
        qualityLabel: '轻量',
        installedByteCount: 4,
        minimumMemoryBytes: 1,
        license: 'test',
        bundled: true,
        files: [
          file('encoder'),
          file('decoder'),
          file('joiner'),
          file('tokens'),
        ],
      ),
      downloadable(
        id: senseVoiceRefinementModelId,
        name: '多语种精修',
        technicalName: 'SenseVoice Small · 本地运行',
        kind: LocalModelKind.refinement,
        files: [file('model'), file('tokens')],
      ),
      downloadable(
        id: balancedRealtimeModelId,
        name: '普通话 · 均衡',
        kind: LocalModelKind.realtime,
        files: [
          file('encoder'),
          file('decoder'),
          file('joiner'),
          file('tokens'),
        ],
      ),
    ],
    rootResolver: () async => root,
    downloader: _WidgetModelDownloader(archive),
    extractor: _WidgetModelExtractor(payloads),
    assetSource: _WidgetModelAssetSource(payloads),
    storageProbe: const _WidgetModelStorageProbe(),
  );
}

class _MissingRealtimeModel extends LocalModelManager {
  final model = OfficialLocalModelCatalog.models.singleWhere(
    (m) => m.id == bilingualRealtimeModelId,
  );
  late LocalModelInstallState state = LocalModelInstallState(
    manifest: model,
    phase: LocalModelInstallPhase.unavailable,
  );
  int downloads = 0;
  int checks = 0;
  Completer<void>? _transfer;
  @override
  Future<void> initialize() async {}
  @override
  bool get hasOperation => state.busy;
  @override
  LocalModelManagerSnapshot get snapshot => LocalModelManagerSnapshot(
    initialized: true,
    activeRealtimeModelId: model.id,
    models: [state],
    refinementSuggestionDismissed: true,
  );
  @override
  Future<LocalModelInstallState?> missingSelectedRealtimeModel() async {
    checks++;
    return state.installed ? null : state;
  }

  @override
  Future<void> download(String modelId) {
    expect(modelId, model.id);
    expect(_transfer, isNull);
    downloads++;
    _transfer = Completer<void>();
    state = LocalModelInstallState(
      manifest: model,
      phase: LocalModelInstallPhase.downloading,
      downloadedBytes: model.downloadByteCount * 2 ~/ 5,
    );
    notifyListeners();
    return _transfer!.future;
  }

  void failDownload() {
    state = state.copyWith(
      phase: LocalModelInstallPhase.failed,
      message: '连接中断',
    );
    _transfer!.completeError(const LocalModelOperationException('连接中断'));
    _transfer = null;
    notifyListeners();
  }

  void finishDownload() {
    state = LocalModelInstallState(
      manifest: model,
      phase: LocalModelInstallPhase.active,
      downloadedBytes: model.downloadByteCount,
    );
    _transfer!.complete();
    _transfer = null;
    notifyListeners();
  }
}

class _WidgetModelDownloader implements LocalModelArtifactDownloader {
  const _WidgetModelDownloader(this.bytes);

  final List<int> bytes;

  @override
  Future<void> download({
    required Uri uri,
    required File destination,
    required int expectedBytes,
    required LocalModelCancellation cancellation,
    required ValueChanged<int> onProgress,
  }) async {
    await destination.writeAsBytes(bytes, flush: true);
    onProgress(bytes.length);
  }
}

class _WidgetModelExtractor implements LocalModelArchiveExtractor {
  const _WidgetModelExtractor(this.payloads);

  final Map<String, List<int>> payloads;

  @override
  Future<void> extract({
    required File archive,
    required Directory destination,
    required LocalModelManifest manifest,
    required LocalModelDownloadArtifact artifact,
  }) async {
    for (final file in manifest.files.where(
      (file) => file.artifactId == artifact.id,
    )) {
      await File(
        '${destination.path}/${file.archivePath}',
      ).writeAsBytes(payloads[file.archivePath]!, flush: true);
    }
  }
}

class _WidgetModelAssetSource implements LocalModelAssetSource {
  const _WidgetModelAssetSource(this.payloads);

  final Map<String, List<int>> payloads;

  @override
  Future<void> copyAsset(String assetPath, File destination) => destination
      .writeAsBytes(payloads[assetPath.split('/').last]!, flush: true);
}

class _WidgetModelStorageProbe implements LocalModelStorageProbe {
  const _WidgetModelStorageProbe();

  @override
  Future<void> prepareStorage(String path) async {}

  @override
  Future<int?> availableBytes(String path) async => 1024 * 1024 * 1024;
}

class _WidgetModelSwitcher implements RealtimeModelRuntimeSwitcher {
  @override
  Future<void> resetRealtimeModel() async {}

  final List<String> modelIds = [];

  @override
  Future<void> switchToRealtimeModel(RealtimeModelFiles candidate) async {
    modelIds.add(candidate.modelId);
  }
}

class _MemoryLanguagePreferences implements LanguagePreferenceStore {
  String? language;
  @override
  Future<String?> read() async => language;
  @override
  Future<void> write(String value) async {
    language = value;
  }
}

class _CountReads extends _FakeSessionExperienceGateway {
  int reads = 0;
  @override
  Future<List<TimelineItem>> timeline(String directory) async {
    reads++;
    return super.timeline(directory);
  }
}
