import '../audio/committed_audio_chunk.dart';
import '../native_values.dart';

/// Position in durable 16 kHz audio at the time the note editor opened.
typedef ThoughtAnchor = ({String sessionId, int sample});

class CaptureSnapshot {
  const CaptureSnapshot({
    required this.state,
    required this.capturedMs,
    required this.committedMs,
    required this.rpoMs,
    required this.chunkCount,
    required this.asrMode,
    required this.asrQueueDepth,
    required this.asrDroppedBuffers,
    required this.asrDroppedSamples,
    required this.asrFailedSamples,
    required this.directory,
    this.bailianRealtime = false,
    this.recordingOnly = false,
    this.cloudStoppedAtSample,
    this.localFromSample,
    int? lastCommittedSample,
    this.captureStoppedAtUs,
    this.sessionId = '',
    this.event,
    this.error,
    this.committedChunk,
    this.s15ElapsedMs = 0,
    this.s15TargetMs = 10800000,
    this.s15BackgroundCount = 0,
    this.s15ProtectedDataUnavailableCount = 0,
    this.interruptionStressCompleted = 0,
    this.interruptionStressTarget = 0,
    this.interruptionStressStatus = '',
    this.userPauseCount = 0,
    this.totalUserPausedMs = 0,
    this.currentUserPauseMs = 0,
    this.canResumeAfterInterruption = false,
  }) : committedSamples = lastCommittedSample ?? committedMs * 16;

  factory CaptureSnapshot.idle() => const CaptureSnapshot(
    state: 'idle',
    capturedMs: 0,
    committedMs: 0,
    rpoMs: 0,
    chunkCount: 0,
    asrMode: 'normal',
    asrQueueDepth: 0,
    asrDroppedBuffers: 0,
    asrDroppedSamples: 0,
    asrFailedSamples: 0,
    directory: '',
    sessionId: '',
  );

  factory CaptureSnapshot.fromMap(Map<Object?, Object?> map) {
    final asr = mapValue(map['asr']);
    final s15 = mapValue(map['s15']);
    final stress = mapValue(map['interruptionStress']);
    return CaptureSnapshot(
      state: map['state']?.toString() ?? 'idle',
      capturedMs: numberValue(map['capturedMs']),
      committedMs: numberValue(map['committedMs']),
      rpoMs: numberValue(map['rpoMs']),
      chunkCount: numberValue(map['chunkCount']),
      lastCommittedSample: (map['lastCommittedSample'] as num?)?.toInt(),
      captureStoppedAtUs: map['captureStoppedAtUs'] is int
          ? map['captureStoppedAtUs'] as int
          : null,
      bailianRealtime: map['bailianRealtime'] == true,
      recordingOnly: map['recordingOnly'] == true,
      cloudStoppedAtSample: (map['cloudStoppedAtSample'] as num?)?.toInt(),
      localFromSample: (map['localFromSample'] as num?)?.toInt(),
      asrMode: asr['mode']?.toString() ?? 'normal',
      asrQueueDepth: numberValue(asr['queueDepth']),
      asrDroppedBuffers: numberValue(asr['droppedBuffers']),
      asrDroppedSamples: numberValue(asr['droppedSamples']),
      asrFailedSamples: numberValue(asr['failedSamples']),
      directory: map['directory']?.toString() ?? '',
      sessionId: map['sessionId']?.toString() ?? '',
      event: map['event']?.toString(),
      error: map['error']?.toString(),
      committedChunk: map['chunk'] == null
          ? null
          : CommittedAudioChunk.fromMap(mapValue(map['chunk'])),
      s15ElapsedMs: numberValue(s15['elapsed_ms']),
      s15TargetMs: numberValue(s15['target_ms']),
      s15BackgroundCount: numberValue(s15['background_count']),
      s15ProtectedDataUnavailableCount: numberValue(
        s15['protected_data_unavailable_count'],
      ),
      interruptionStressCompleted: numberValue(stress['completed_count']),
      interruptionStressTarget: numberValue(stress['target_count']),
      interruptionStressStatus: stress['status']?.toString() ?? '',
      userPauseCount: numberValue(map['userPauseCount']),
      totalUserPausedMs: numberValue(map['totalUserPausedMs']),
      currentUserPauseMs: numberValue(map['currentUserPauseMs']),
      canResumeAfterInterruption: map['canResumeAfterInterruption'] == true,
    );
  }

  /// One-shot native stop event. Never stored in session metadata.
  final int? captureStoppedAtUs;
  final String state;
  final int capturedMs;
  final int committedMs;
  final int rpoMs;
  final int chunkCount;
  final bool bailianRealtime;
  final bool recordingOnly;
  final int? cloudStoppedAtSample;
  final int? localFromSample;
  final int committedSamples;
  final String asrMode;
  final int asrQueueDepth;
  final int asrDroppedBuffers;
  final int asrDroppedSamples;
  final int asrFailedSamples;
  final String directory;
  final String sessionId;
  final String? event;
  final String? error;
  final CommittedAudioChunk? committedChunk;
  final int s15ElapsedMs;
  final int s15TargetMs;
  final int s15BackgroundCount;
  final int s15ProtectedDataUnavailableCount;
  final int interruptionStressCompleted;
  final int interruptionStressTarget;
  final String interruptionStressStatus;
  final int userPauseCount;
  final int totalUserPausedMs;
  final int currentUserPauseMs;
  final bool canResumeAfterInterruption;

  bool get isRecording => state == 'recording' || state == 'interrupted';
  bool get isUserPaused => state == 'paused';
  bool get isActiveCapture => const {
    'preparing',
    'recording',
    'pausing',
    'paused',
    'resuming',
    'interrupted',
    'finalizing',
  }.contains(state);
  bool get isTransitioning =>
      state == 'authorizing' ||
      state == 'preparing' ||
      state == 'pausing' ||
      state == 'resuming' ||
      state == 'finalizing';
  bool get canStart =>
      state == 'idle' || state == 'completed' || state == 'completed_with_gaps';
  bool get canStop =>
      state == 'recording' || state == 'interrupted' || state == 'paused';
  bool get canPause => state == 'recording';
  bool get canResume =>
      state == 'paused' ||
      (state == 'interrupted' && canResumeAfterInterruption);
  bool get rpoPass => rpoMs <= 2000;
}
