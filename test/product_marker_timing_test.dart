import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/app_coordinator.dart';

import 'support/product/actions.dart';
import 'support/product/app.dart';
import 'support/product/capture.dart';
import 'support/product/sessions.dart';

class _MarkerCapture extends FakeCaptureGateway {
  Completer<void>? read;
  Completer<void>? bookmark;
  Completer<void>? cameraReply;
  bool failRead = false;
  int attempts = 0;

  @override
  Future<List<TimelineItem>> timeline(String directory) async {
    final rows = await super.timeline(directory);
    await read?.future;
    if (failRead) throw StateError('Timeline unavailable');
    return rows;
  }

  @override
  Future<Map<Object?, Object?>> openCamera() async {
    final result = await super.openCamera();
    await cameraReply?.future;
    return result;
  }

  @override
  Future<Map<Object?, Object?>> addBookmark() async {
    attempts++;
    await bookmark?.future;
    return super.addBookmark();
  }
}

void main() {
  final photo = find.byKey(const Key('product-capture-photo'));
  final flag = find.byKey(const Key('product-capture-bookmark'));
  final note = find.byKey(const Key('product-capture-thought'));

  Future<_MarkerCapture> open(WidgetTester tester) async {
    final capture = _MarkerCapture();
    await tester.pumpWidget(productTestApp(FakeSessionRepository(), capture));
    await tester.pumpAndSettle();
    await startProductCapture(tester);
    return capture;
  }

  testWidgets(
    'slow timeline cannot swallow a highlight after a photo or keep a saved note open',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.reset);
      final capture = await open(tester);
      await tester.tap(flag);
      await tester.pumpAndSettle();
      await tester.tap(photo);
      await tester.pumpAndSettle();
      capture.current = CaptureSnapshot.fromMap({
        'state': 'recording',
        'directory': capture.current.directory,
        'sessionId': capture.current.sessionId,
        'committedMs': 279000,
        'capturedMs': 279000,
      });
      capture.emit(capture.current);
      final stalledRead = capture.read = Completer<void>();
      await tester.tap(find.byKey(const Key('confirm-open-product-camera')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(capture.cameraCount, 1);
      await tester.tap(flag);
      await tester.pump();
      expect(capture.bookmarkCount, 2);
      await tester.tap(note);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final input = find.byKey(const Key('product-thought-input'));
      expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
      await tester.enterText(input, 'Launch date to confirm');
      await tester.pump();
      await tester.tap(find.byKey(const Key('save-product-thought')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(input, findsNothing);
      await tester.tap(flag);
      await tester.pump();
      expect(capture.timelineItems.map((item) => item.type), [
        'bookmark',
        'image',
        'bookmark',
        'thought',
        'bookmark',
      ]);
      expect(capture.timelineItems[2].atMs, 279000);
      expect(capture.thoughts.single, 'Launch date to confirm');
      stalledRead.complete();
      await tester.pumpAndSettle();
      expect(capture.bookmarkCount, 3);
      expect(
        find.byKey(const Key('product-timeline-evt_bookmark_3')),
        findsOneWidget,
      );
      expect(capture.current.state, 'recording');
    },
  );

  testWidgets(
    'a delayed camera result does not block a highlight after returning to the dock',
    (tester) async {
      final capture = await open(tester);
      final pending = capture.cameraReply = Completer<void>();
      await tester.tap(photo);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-open-product-camera')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(capture.cameraCount, 1);
      await tester.tap(flag);
      await tester.pump();
      expect(capture.bookmarkCount, 1);
      final stop = find.byKey(const Key('end-product-recording'));
      expect(tester.widget<FilledButton>(stop).onPressed, isNull);
      pending.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(stop).onPressed, isNotNull);
      expect(capture.timelineItems.map((i) => i.type), ['image', 'bookmark']);
    },
  );

  testWidgets(
    'a pending highlight does not consume a note tap or allow duplicate writes and stop',
    (tester) async {
      final capture = await open(tester);
      final write = capture.bookmark = Completer<void>();
      await tester.tap(flag);
      await tester.pump();
      await tester.tap(flag);
      await tester.pump();
      expect(capture.attempts, 1);
      final stop = find.byKey(const Key('end-product-recording'));
      expect(tester.widget<FilledButton>(stop).onPressed, isNull);
      await tester.tap(note);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final input = find.byKey(const Key('product-thought-input'));
      await tester.enterText(input, 'Keep this draft');
      await tester.pump();
      write.complete();
      await tester.pumpAndSettle();
      final editor = tester.widget<TextField>(input);
      expect(editor.controller!.text, 'Keep this draft');
      expect(editor.focusNode!.hasFocus, isTrue);
      expect(tester.widget<FilledButton>(stop).onPressed, isNotNull);
      expect(capture.bookmarkCount, 1);
    },
  );

  testWidgets(
    'a failed write releases the highlight control and failed reads never invent a count',
    (tester) async {
      final capture = await open(tester);
      capture.bookmark = Completer<void>();
      await tester.tap(flag);
      await tester.pump();
      capture.bookmark!.completeError(StateError('Write failed'));
      await tester.pumpAndSettle();
      expect(capture.bookmarkCount, 0);
      expect(
        find.text(l10n.highlightWasNotSavedRecordingContinuesTry),
        findsOneWidget,
      );
      capture.bookmark = null;
      capture.failRead = true;
      await tester.tap(flag);
      await tester.pumpAndSettle();
      expect(capture.bookmarkCount, 1);
      expect(find.text(l10n.highlightSavedAtThisMoment), findsOneWidget);
      expect(capture.current.state, 'recording');
      expect(capture.stopCount, 0);
    },
  );

  testWidgets(
    'permission returned after a session switch cannot open the camera on the next recording',
    (tester) async {
      final permission = Completer<void>();
      final capture = _MarkerCapture();
      final system = FakeProductSystemGateway(
        cameraPermission: ProductPermissionStatus.notDetermined,
      )..requestCompletion = permission.future;
      final app = AppCoordinator(
        captureGateway: capture,
        sessionRepository: FakeSessionRepository(),
        systemGateway: system,
      );
      addTearDown(app.dispose);
      await app.initialize();
      await app.startRecording(null);
      final pending = app.openCamera();
      await tester.pump();
      expect(system.requestedPermissions, [ProductPermission.camera]);
      capture.current = CaptureSnapshot.fromMap({
        'state': 'recording',
        'directory': '/tmp/second',
        'sessionId': 'second',
        'committedMs': 1000,
        'capturedMs': 1000,
      });
      capture.emit(capture.current);
      final stopped = expectLater(pending, throwsStateError);
      permission.complete();
      await stopped;
      expect(capture.cameraCount, 0);
      expect(app.capture.sessionId, 'second');
      await app.addBookmark();
      expect(capture.bookmarkCount, 1);
    },
  );
}
