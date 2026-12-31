import 'dart:async';

import 'package:momentai/core/capture/capture_gateway.dart';
import 'package:momentai/domain/session/capture_snapshot.dart';
import 'package:momentai/domain/session/recovery.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';

class FakeCaptureGateway implements CaptureGateway {
  FakeCaptureGateway({
    List<List<RecoveryCandidate>>? recoveryScans,
    this.startState = 'recording',
    this.stopState = 'completed',
    this.recoveryOutcome,
  }) : _recoveryScans = recoveryScans ?? const [];

  final _events = StreamController<CaptureSnapshot>.broadcast(sync: true);
  CaptureSnapshot current = CaptureSnapshot.idle();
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

  void emit(CaptureSnapshot snapshot) => _events.add(snapshot);

  @override
  Stream<CaptureSnapshot> get events => _events.stream;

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
  Future<Map<Object?, Object?>> addThought(
    String text, {
    ThoughtAnchor? anchor,
  }) async {
    final sample = anchor?.sample ?? current.committedSamples;
    if (anchor != null &&
        (anchor.sessionId != current.sessionId ||
            sample < 0 ||
            sample > current.committedSamples)) {
      throw StateError('Invalid note position');
    }
    thoughts.add(text.trim());
    timelineItems.add(
      TimelineItem.fromMap({
        'kind': 'captureEvent',
        'eventId': 'evt_thought_${thoughts.length}',
        'type': 'thought',
        'captureState': 'committed',
        'sampleOffset': sample,
        'atMs': sample ~/ 16,
        'payload': {'text': text.trim(), 'source': 'user_text'},
      }),
    );
    return {
      'eventId': 'evt_thought_${thoughts.length}',
      'atMs': sample ~/ 16,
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
  Future<CaptureSnapshot> snapshot() async => current;

  @override
  Future<List<TimelineItem>> timeline(String directory) async =>
      List.unmodifiable(timelineItems);

  @override
  Future<CaptureSnapshot> start({
    required String title,
    bool bailianRealtime = false,
    bool recordingOnly = false,
  }) async {
    startTitles.add(title);
    startedWithCloud = bailianRealtime;
    if (startError != null) throw startError!;
    current = CaptureSnapshot(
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
  Future<CaptureSnapshot> stop() async {
    stopCount += 1;
    current = CaptureSnapshot(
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
  Future<CaptureSnapshot> pause() async {
    recordingPauseCount += 1;
    current = CaptureSnapshot(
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
  Future<CaptureSnapshot> resume() async {
    recordingResumeCount += 1;
    current = CaptureSnapshot(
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
