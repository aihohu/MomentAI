import '../../domain/session/capture_snapshot.dart';
import '../../domain/session/recovery.dart';
import '../../domain/timeline/timeline_item.dart';
import '../session/recording_ports.dart';

abstract interface class CaptureGateway {
  Stream<CaptureSnapshot> get events;
  Future<CaptureSnapshot> snapshot();
  Future<CaptureSnapshot> start({
    required String title,
    bool bailianRealtime = false,
    bool recordingOnly = false,
  });
  Future<CaptureSnapshot> stop();
  Future<CaptureSnapshot> pause();
  Future<CaptureSnapshot> resume();
  Future<List<RecoveryCandidate>> scanRecovery();
  Future<RecoveryOutcome> recover(String directory);
  Future<Map<Object?, Object?>> openCamera();
  Future<Map<Object?, Object?>> addBookmark();
  Future<Map<Object?, Object?>> addThought(
    String text, {
    ThoughtAnchor? anchor,
  });
  Future<List<TimelineItem>> timeline(String directory);
}

class ProductCaptureGateway implements CaptureGateway {
  const ProductCaptureGateway(this._bridge);

  final CaptureRuntime _bridge;

  @override
  Stream<CaptureSnapshot> get events => _bridge.events;

  @override
  Future<List<RecoveryCandidate>> scanRecovery() => _bridge.scanRecovery();

  @override
  Future<RecoveryOutcome> recover(String directory) async =>
      RecoveryOutcome.fromMap(await _bridge.recover(directory));

  @override
  Future<Map<Object?, Object?>> openCamera() => _bridge.openCamera();

  @override
  Future<Map<Object?, Object?>> addBookmark() => _bridge.addBookmark();

  @override
  Future<Map<Object?, Object?>> addThought(
    String text, {
    ThoughtAnchor? anchor,
  }) => _bridge.addThought(text, anchor: anchor);

  @override
  Future<List<TimelineItem>> timeline(String directory) =>
      _bridge.timeline(directory);

  @override
  Future<CaptureSnapshot> snapshot() => _bridge.snapshot();

  @override
  Future<CaptureSnapshot> start({
    required String title,
    bool bailianRealtime = false,
    bool recordingOnly = false,
  }) => _bridge.start(
    title: title,
    bailianRealtime: bailianRealtime,
    recordingOnly: recordingOnly,
  );

  @override
  Future<CaptureSnapshot> stop() => _bridge.stop();

  @override
  Future<CaptureSnapshot> pause() => _bridge.pauseRecording();

  @override
  Future<CaptureSnapshot> resume() => _bridge.resumeRecording();
}
