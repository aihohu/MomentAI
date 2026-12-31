import '../../domain/audio/committed_audio_chunk.dart';
import '../../domain/audio/playback_snapshot.dart';
import '../../domain/session/capture_snapshot.dart';
import '../../domain/session/recovery.dart';
import '../../domain/session/session_export_result.dart';
import '../../domain/timeline/timeline_item.dart';
import '../../domain/transcript/transcript_segment.dart';

abstract interface class RecordingEvents {
  Stream<CaptureSnapshot> get events;
}

abstract interface class TimelineReader {
  Future<List<TimelineItem>> timeline(String directory);
}

abstract interface class CommittedAudioReader {
  Future<List<CommittedAudioChunk>> committedChunks(
    String directory, {
    int afterSample = 0,
  });
}

abstract interface class TranscriptStore implements TimelineReader {
  Future<void> commitTranscriptSegment(TranscriptSegment segment);
  Future<void> commitStage1Event(
    String directory, {
    required String type,
    required int sampleOffset,
    Map<String, Object?> payload = const {},
  });
}

abstract interface class TranscriptionRuntime
    implements RecordingEvents, CommittedAudioReader, TranscriptStore {}

abstract interface class CloudRecordingPort implements TranscriptStore {
  Future<void> stopCloudAudio(String sessionId, {required bool useLocal});
}

abstract interface class CaptureRuntime
    implements RecordingEvents, TimelineReader {
  Future<CaptureSnapshot> start({
    String title = 'Stage 1 Capture Alpha',
    bool bailianRealtime = false,
    bool recordingOnly = false,
  });
  Future<CaptureSnapshot> stop();
  Future<CaptureSnapshot> pauseRecording();
  Future<CaptureSnapshot> resumeRecording();
  Future<CaptureSnapshot> snapshot();
  Future<Map<Object?, Object?>> openCamera();
  Future<Map<Object?, Object?>> addBookmark();
  Future<Map<Object?, Object?>> addThought(
    String text, {
    ThoughtAnchor? anchor,
  });
  Future<List<RecoveryCandidate>> scanRecovery();
  Future<Map<Object?, Object?>> recover(String directory);
}

abstract interface class SessionExportPort {
  Future<SessionExportResult> exportSession(String directory);
  Future<void> shareExport(String archivePath);
}

abstract interface class PlaybackPort {
  Stream<PlaybackSnapshot> get playbackEvents;

  Future<PlaybackSnapshot> startPlayback(
    String directory, {
    required int sampleOffset,
    required String anchorId,
    required String anchorType,
    double speed = 1,
    int? endSample,
    bool playImmediately = true,
  });
  Future<void> setPlaybackSpeed(double speed);
  Future<PlaybackSoundSettings> getPlaybackSound();
  Future<PlaybackSoundSettings> setPlaybackSound(
    PlaybackSoundSettings settings,
  );
  Future<PlaybackSnapshot> pausePlayback();
  Future<PlaybackSnapshot> resumePlayback();
  Future<PlaybackSnapshot> seekPlayback(int sampleOffset);
  Future<PlaybackSnapshot> stopPlayback();
}

abstract interface class SessionMediaPort
    implements
        TimelineReader,
        CommittedAudioReader,
        PlaybackPort,
        SessionExportPort {}
