import 'dart:async';

import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/domain/audio/playback_snapshot.dart';
import 'package:momentai/domain/session/session_export_result.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';

class FakeSessionExperienceGateway implements SessionExperienceGateway {
  FakeSessionExperienceGateway({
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
        ? speakerDocument(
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

  SpeakerDiarizationDocument speakerDocument({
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
