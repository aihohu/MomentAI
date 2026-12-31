import 'dart:io';

import 'package:flutter/services.dart';

import '../core/session/recording_ports.dart';
import '../domain/audio/committed_audio_chunk.dart';
import '../domain/audio/playback_snapshot.dart';
import '../domain/native_values.dart';
import '../domain/session/capture_snapshot.dart';
import '../domain/session/recovery.dart';
import '../domain/session/session_export_result.dart';
import '../domain/timeline/timeline_item.dart';
import '../domain/transcript/transcript_segment.dart';

export '../domain/native_values.dart';
export '../domain/session/recovery.dart';
export '../domain/session/session_export_result.dart';

// Preserve the existing diagnostics and adapter API.
typedef PoCSnapshot = CaptureSnapshot;
typedef RecordingCloudControl = CloudRecordingPort;

abstract interface class RecordingDiagnostics {
  Future<void> injectAudioInterruptionForTest({int durationMs = 3000});
  Future<Map<Object?, Object?>> runInterruptionStressTest({
    int count = 100,
    int durationMs = 500,
    int settleMs = 250,
  });
  Future<PoCSnapshot> injectLowStorageForTest({
    int simulatedAvailableBytes = 64 * 1024 * 1024,
  });
  Future<Map<Object?, Object?>> compatibilityReport();
  Future<void> setASRMode(String mode);
  Future<void> terminateForRecoveryTest();
}

abstract interface class PoCBridge
    implements
        CaptureRuntime,
        TranscriptionRuntime,
        SessionMediaPort,
        RecordingDiagnostics {}

class NativePoCBridge implements PoCBridge, RecordingCloudControl {
  @override
  Future<void> stopCloudAudio(String sessionId, {required bool useLocal}) =>
      _methods.invokeMethod<void>('stopCloudAudio', {
        'sessionId': sessionId,
        'useLocal': useLocal,
      });

  static const _methods = MethodChannel('org.hohu.momentai.poc/methods');
  static const _eventChannel = EventChannel('org.hohu.momentai.poc/events');
  static const _playbackEventChannel = EventChannel(
    'org.hohu.momentai.poc/playback_events',
  );
  Stream<PoCSnapshot>? _eventStream;
  Stream<PlaybackSnapshot>? _playbackEventStream;

  @override
  Stream<PoCSnapshot> get events {
    if (!Platform.isIOS && !Platform.isAndroid) {
      return const Stream<PoCSnapshot>.empty();
    }
    return _eventStream ??= _eventChannel
        .receiveBroadcastStream()
        .map((event) => PoCSnapshot.fromMap(mapValue(event)))
        .asBroadcastStream();
  }

  @override
  Stream<PlaybackSnapshot> get playbackEvents {
    if (!Platform.isIOS && !Platform.isAndroid) {
      return const Stream<PlaybackSnapshot>.empty();
    }
    return _playbackEventStream ??= _playbackEventChannel
        .receiveBroadcastStream()
        .map((event) => PlaybackSnapshot.fromMap(mapValue(event)))
        .asBroadcastStream();
  }

  @override
  Future<PoCSnapshot> start({
    String title = 'Stage 1 Capture Alpha',
    bool bailianRealtime = false,
    bool recordingOnly = false,
  }) async {
    ensureMobile();
    return PoCSnapshot.fromMap(
      mapValue(
        await _methods.invokeMethod<Object?>('start', {
          'title': title,
          if (recordingOnly) 'recordingOnly': true,
          if (bailianRealtime && !recordingOnly) 'bailianRealtime': true,
        }),
      ),
    );
  }

  @override
  Future<PoCSnapshot> stop() async {
    ensureMobile();
    return PoCSnapshot.fromMap(
      mapValue(await _methods.invokeMethod<Object?>('stop')),
    );
  }

  @override
  Future<PoCSnapshot> pauseRecording() async {
    ensureMobile();
    return PoCSnapshot.fromMap(
      mapValue(await _methods.invokeMethod<Object?>('pauseRecording')),
    );
  }

  @override
  Future<PoCSnapshot> resumeRecording() async {
    ensureMobile();
    return PoCSnapshot.fromMap(
      mapValue(await _methods.invokeMethod<Object?>('resumeRecording')),
    );
  }

  @override
  Future<PoCSnapshot> snapshot() async {
    ensureMobile();
    return PoCSnapshot.fromMap(
      mapValue(await _methods.invokeMethod<Object?>('snapshot')),
    );
  }

  @override
  Future<void> injectAudioInterruptionForTest({int durationMs = 3000}) async {
    ensureMobile();
    await _methods.invokeMethod<Object?>('injectAudioInterruptionForTest', {
      'durationMs': durationMs,
    });
  }

  @override
  Future<Map<Object?, Object?>> runInterruptionStressTest({
    int count = 100,
    int durationMs = 500,
    int settleMs = 250,
  }) async {
    ensureMobile();
    return mapValue(
      await _methods.invokeMethod<Object?>('runInterruptionStressTest', {
        'count': count,
        'durationMs': durationMs,
        'settleMs': settleMs,
      }),
    );
  }

  @override
  Future<PoCSnapshot> injectLowStorageForTest({
    int simulatedAvailableBytes = 64 * 1024 * 1024,
  }) async {
    ensureMobile();
    return PoCSnapshot.fromMap(
      mapValue(
        await _methods.invokeMethod<Object?>('injectLowStorageForTest', {
          'simulatedAvailableBytes': simulatedAvailableBytes,
        }),
      ),
    );
  }

  @override
  Future<Map<Object?, Object?>> compatibilityReport() async {
    ensureMobile();
    return mapValue(
      await _methods.invokeMethod<Object?>('compatibilityReport'),
    );
  }

  @override
  Future<void> setASRMode(String mode) async {
    ensureMobile();
    await _methods.invokeMethod<Object?>('setASRMode', {'mode': mode});
  }

  @override
  Future<Map<Object?, Object?>> openCamera() async {
    ensureMobile();
    return mapValue(await _methods.invokeMethod<Object?>('openCamera'));
  }

  @override
  Future<Map<Object?, Object?>> addBookmark() async {
    ensureMobile();
    return mapValue(await _methods.invokeMethod<Object?>('addBookmark'));
  }

  @override
  Future<Map<Object?, Object?>> addThought(
    String text, {
    ThoughtAnchor? anchor,
  }) async {
    ensureMobile();
    return mapValue(
      await _methods.invokeMethod<Object?>('addThought', {
        'text': text,
        if (anchor != null) ...{
          'sessionId': anchor.sessionId,
          'sampleOffset': anchor.sample,
        },
      }),
    );
  }

  @override
  Future<List<RecoveryCandidate>> scanRecovery() async {
    if (!Platform.isIOS && !Platform.isAndroid) return const [];
    final raw =
        await _methods.invokeListMethod<Object?>('scanRecovery') ?? const [];
    return raw
        .map((item) => RecoveryCandidate.fromMap(mapValue(item)))
        .toList();
  }

  @override
  Future<Map<Object?, Object?>> recover(String directory) async {
    ensureMobile();
    return mapValue(
      await _methods.invokeMethod<Object?>('recover', {'directory': directory}),
    );
  }

  @override
  Future<List<CommittedAudioChunk>> committedChunks(
    String directory, {
    int afterSample = 0,
  }) async {
    ensureMobile();
    final raw =
        await _methods.invokeListMethod<Object?>('committedChunks', {
          'directory': directory,
          'afterSample': afterSample,
        }) ??
        const [];
    return raw
        .map((item) => CommittedAudioChunk.fromMap(mapValue(item)))
        .toList(growable: false);
  }

  @override
  Future<void> commitTranscriptSegment(TranscriptSegment segment) async {
    ensureMobile();
    await _methods.invokeMethod<Object?>('commitTranscriptSegment', {
      'directory': segment.directory,
      'segment': segment.toMap(),
    });
  }

  @override
  Future<void> commitStage1Event(
    String directory, {
    required String type,
    required int sampleOffset,
    Map<String, Object?> payload = const {},
  }) async {
    ensureMobile();
    await _methods.invokeMethod<Object?>('commitStage1Event', {
      'directory': directory,
      'type': type,
      'sampleOffset': sampleOffset,
      'payload': payload,
    });
  }

  @override
  Future<List<TimelineItem>> timeline(String directory) async {
    ensureMobile();
    final raw =
        await _methods.invokeListMethod<Object?>('timeline', {
          'directory': directory,
        }) ??
        const [];
    return raw
        .map((item) => TimelineItem.fromMap(mapValue(item)))
        .toList(growable: false);
  }

  @override
  Future<SessionExportResult> exportSession(String directory) async {
    ensureMobile();
    return SessionExportResult.fromMap(
      mapValue(
        await _methods.invokeMethod<Object?>('exportSession', {
          'directory': directory,
        }),
      ),
    );
  }

  @override
  Future<void> shareExport(String archivePath) async {
    ensureMobile();
    await _methods.invokeMethod<Object?>('shareExport', {
      'archivePath': archivePath,
    });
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
    ensureMobile();
    return PlaybackSnapshot.fromMap(
      mapValue(
        await _methods.invokeMethod<Object?>('startPlayback', {
          'directory': directory,
          'sampleOffset': sampleOffset,
          'anchorId': anchorId,
          'anchorType': anchorType,
          'speed': speed,
          'endSample': ?endSample,
          if (!playImmediately) 'playImmediately': false,
        }),
      ),
    );
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    ensureMobile();
    await _methods.invokeMethod<void>('setPlaybackSpeed', {'speed': speed});
  }

  @override
  Future<PlaybackSoundSettings> getPlaybackSound() async {
    ensureMobile();
    return PlaybackSoundSettings.fromMap(
      mapValue(await _methods.invokeMethod<Object?>('getPlaybackSound')),
    );
  }

  @override
  Future<PlaybackSoundSettings> setPlaybackSound(
    PlaybackSoundSettings settings,
  ) async {
    ensureMobile();
    return PlaybackSoundSettings.fromMap(
      mapValue(
        await _methods.invokeMethod<Object?>('setPlaybackSound', {
          'volume': settings.volume,
          'enhanced': settings.enhanced,
        }),
      ),
    );
  }

  @override
  Future<PlaybackSnapshot> pausePlayback() async {
    ensureMobile();
    return PlaybackSnapshot.fromMap(
      mapValue(await _methods.invokeMethod<Object?>('pausePlayback')),
    );
  }

  @override
  Future<PlaybackSnapshot> resumePlayback() async {
    ensureMobile();
    return PlaybackSnapshot.fromMap(
      mapValue(await _methods.invokeMethod<Object?>('resumePlayback')),
    );
  }

  @override
  Future<PlaybackSnapshot> seekPlayback(int sampleOffset) async {
    ensureMobile();
    return PlaybackSnapshot.fromMap(
      mapValue(
        await _methods.invokeMethod<Object?>('seekPlayback', {
          'sampleOffset': sampleOffset,
        }),
      ),
    );
  }

  @override
  Future<PlaybackSnapshot> stopPlayback() async {
    ensureMobile();
    return PlaybackSnapshot.fromMap(
      mapValue(await _methods.invokeMethod<Object?>('stopPlayback')),
    );
  }

  @override
  Future<void> terminateForRecoveryTest() async {
    ensureMobile();
    await _methods.invokeMethod<Object?>('terminateForRecoveryTest');
  }

  void ensureMobile() {
    if (!Platform.isIOS && !Platform.isAndroid) {
      throw UnsupportedError(
        'The recording runtime supports iOS and Android only.',
      );
    }
  }
}
