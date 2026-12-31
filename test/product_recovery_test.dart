import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/domain/session/recovery.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/app_coordinator.dart';

import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/experience.dart';
import 'support/product/sessions.dart';

void main() {
  testWidgets('a stopped process leaves a recoverable row, not a live badge', (
    t,
  ) async {
    const c = RecoveryCandidate(
      sessionId: 'old',
      directory: '/tmp/old',
      state: 'recording',
      committedMs: 52000,
      rpoMs: 0,
      rpoPass: true,
    );
    final repo = FakeSessionRepository(
      initialItems: [
        SessionSummary.fromMap({
          'sessionId': 'old',
          'directory': '/tmp/old',
          'state': 'recording',
          'title': 'Paused interview',
          'lastCommittedSample': 832000,
        }),
      ],
    );
    await t.pumpWidget(
      productTestApp(
        repo,
        FakeCaptureGateway(
          recoveryScans: const [
            [c],
          ],
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('待恢复'), findsOneWidget);
    await t.tap(find.text('Paused interview'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('product-recovery-page')), findsOneWidget);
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
        productTestApp(
          FakeSessionRepository(initialItems: [recovered]),
          FakeCaptureGateway(),
          experience: FakeSessionExperienceGateway(),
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

  testWidgets('completed with gaps opens details with a persistent warning', (
    tester,
  ) async {
    final repository = FakeSessionRepository(
      activeSessionStatus: SessionStatus.completedWithGaps,
    );
    final capture = FakeCaptureGateway(stopState: 'completed_with_gaps');
    await tester.pumpWidget(productTestApp(repository, capture));
    await tester.pumpAndSettle();

    await startProductCapture(tester);
    await tester.tap(find.byKey(const Key('end-product-recording')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-end-product-recording')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const Key('product-session-detail')), findsOneWidget);
    expect(find.text('已保存可恢复的部分。'), findsOneWidget);
    expect(
      find.text(l10n.thisRecordingHasConfirmedGapsTheTimeline),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 4));
    expect(
      find.text(l10n.thisRecordingHasConfirmedGapsTheTimeline),
      findsOneWidget,
    );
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
    final system = FakeProductSystemGateway(
      microphonePermission: ProductPermissionStatus.denied,
      cameraPermission: ProductPermissionStatus.restricted,
    );
    await tester.pumpWidget(
      productTestApp(
        FakeSessionRepository(),
        FakeCaptureGateway(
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

    await openSettingsItem(tester, 'settings-privacy');
    await tapPrivacyAction(tester, 'privacy-system-settings');
    expect(tester.takeException(), isNull);
    expect(system.openSettingsCount, 1);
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
        final recovered = sessionSummary(
          id: 'session_recovered',
          title: '待恢复访谈',
          startedAt: DateTime(2026, 8, 17, 20),
          durationMs: damaged ? 0 : 12000,
          status: damaged
              ? SessionStatus.completedWithGaps
              : SessionStatus.completed,
          imageCount: 2,
        );
        final repository = FakeSessionRepository(initialItems: [recovered]);
        final capture = FakeCaptureGateway(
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
        final experience = FakeSessionExperienceGateway();
        await tester.pumpWidget(
          productTestApp(repository, capture, experience: experience),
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
    final capture = FakeCaptureGateway(
      recoveryScans: [
        const [staleCandidate],
        const [],
      ],
    );
    final coordinator = AppCoordinator(
      captureGateway: capture,
      sessionRepository: FakeSessionRepository(),
      systemGateway: FakeProductSystemGateway(),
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
