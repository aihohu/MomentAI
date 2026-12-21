import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/session/session_transfer_gateway.dart';
import 'package:momentai/domain/session/session_export_result.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/product_theme.dart';
import 'package:momentai/product/session_detail_controller.dart';
import 'package:momentai/product/widgets/session_export_sheet.dart';
import 'package:momentai/product/widgets/session_playback_bar.dart';

import 'support/product/experience.dart';
import 'support/product/sessions.dart';
import 'support/product/transfer.dart';

void main() {
  SessionDetailController open(
    FakeSessionExperienceGateway gateway, {
    SessionTransferGateway transfer = const NativeSessionTransferGateway(),
  }) {
    final controller = SessionDetailController(
      session: sessionSummary(
        id: 'session_2',
        title: 'Interview',
        startedAt: DateTime(2026, 12, 12),
        durationMs: gateway.playbackDurationMs,
      ),
      gateway: gateway,
      transferGateway: transfer,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  testWidgets(
    'drag preview survives a playback tick and seeks once on release',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final gateway = FakeSessionExperienceGateway();
      final controller = open(gateway);
      await controller.initialize();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildProductTheme(brightness: Brightness.dark),
          home: Scaffold(
            bottomNavigationBar: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => SessionPlaybackBar(
                controller: controller,
                showAi: true,
                onAi: null,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('product-playback-toggle')));
      await tester.pumpAndSettle();
      final slider = find.byKey(const Key('product-playback-slider'));
      final drag = await tester.startGesture(tester.getCenter(slider));
      await drag.moveBy(const Offset(50, 0));
      await tester.pump();
      final preview = tester.widget<Slider>(slider).value;
      expect(preview, greaterThan(gateway.playbackDurationMs / 2));
      gateway.emitPlaybackPosition(16000);
      await tester.pump();
      expect(controller.playbackPositionMs, 1000);
      expect(tester.widget<Slider>(slider).value, preview);
      expect(gateway.seekCount, 0);
      await drag.up();
      await tester.pumpAndSettle();
      expect(gateway.seekCount, 1);
      expect(gateway.current.positionSample, preview.round() * 16);
      expect(gateway.current.isPlaying, isTrue);
    },
  );

  testWidgets(
    'out-of-range content blocks the archive but allows audio sharing',
    (tester) async {
      final transfer = FakeTransferGateway();
      final gateway = _OutOfRangeGateway();
      final controller = open(gateway, transfer: transfer);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildProductTheme(),
          home: Scaffold(body: SessionExportSheet(controller: controller)),
        ),
      );
      final export = find.byKey(const Key('generate-product-export'));
      await tester.ensureVisible(export);
      await tester.tap(export);
      await tester.pumpAndSettle();
      expect(find.text(l10n.transferAudioBoundary), findsOneWidget);
      expect(find.byKey(const Key('share-product-export')), findsNothing);
      expect(controller.exportResult, isNull);
      expect(transfer.formats, isEmpty);
      final audio = find.byKey(const Key('share-session-audio'));
      await tester.ensureVisible(audio);
      await tester.tap(audio);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-share-record')));
      await tester.pumpAndSettle();
      expect(transfer.formats, [SessionShareFormat.audio]);

      gateway.outOfRange = false;
      await controller.generateExport();
      expect(controller.exportResult, isNotNull);
      gateway.outOfRange = true;
      await controller.generateExport();
      expect(controller.exportResult, isNull);
      await controller.shareExport();
      expect(gateway.shareCount, 0);
    },
  );

  testWidgets('retrying a failed share reuses the successful export', (
    tester,
  ) async {
    final gateway = _RetryGateway();
    final controller = open(gateway);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildProductTheme(),
        home: Scaffold(body: SessionExportSheet(controller: controller)),
      ),
    );
    Future<void> tap(Finder action) async {
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
    }

    final export = find.byKey(const Key('generate-product-export'));
    final share = find.byKey(const Key('share-product-export'));
    await tap(export);
    expect(find.text(l10n.audioImportNoSpace), findsOneWidget);
    expect(share, findsNothing);
    await tap(export);
    expect(find.text(l10n.audioImportNoSpace), findsNothing);
    expect(export, findsNothing);
    await tap(share);
    expect(find.text(l10n.homeShareFailed), findsOneWidget);
    expect(gateway.lastSharedPath, isNull);
    await tap(share);
    expect(find.text(l10n.homeShareFailed), findsNothing);
    expect(gateway.lastSharedPath, controller.exportResult!.archivePath);
    expect(gateway.exportCount, 1);
    expect(gateway.shareCount, 1);
  });
}

class _OutOfRangeGateway extends FakeSessionExperienceGateway {
  bool outOfRange = true;

  @override
  Future<SessionExportResult> exportSession(String directory) async {
    if (outOfRange) throw PlatformException(code: 'transfer_audio_boundary');
    return super.exportSession(directory);
  }
}

class _RetryGateway extends FakeSessionExperienceGateway {
  bool _failExport = true;
  bool _failShare = true;

  @override
  Future<SessionExportResult> exportSession(String directory) async {
    if (_failExport) {
      _failExport = false;
      throw PlatformException(code: 'transfer_space');
    }
    return super.exportSession(directory);
  }

  @override
  Future<void> shareExport(String archivePath) async {
    if (_failShare) {
      _failShare = false;
      throw StateError('Unable to open the share sheet');
    }
    await super.shareExport(archivePath);
  }
}
