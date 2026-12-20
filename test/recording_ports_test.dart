import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/capture/capture_gateway.dart';
import 'package:momentai/core/session/recording_ports.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/domain/transcript/transcript_segment.dart';
import 'package:momentai/poc/poc_bridge.dart' show NativePoCBridge;

// Only the host check is omitted. The adapter and channel codec are real.
class _ChannelBridge extends NativePoCBridge {
  @override
  void ensureMobile() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.hohu.momentai.poc/methods');
  const directory = 'sessions/test';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  final replies = <String, Object?>{};
  setUp(() {
    calls.clear();
    replies.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return replies[call.method];
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('recording only never enables the cloud audio feed', () async {
    final capture = ProductCaptureGateway(_ChannelBridge());
    await capture.start(
      title: 'Interview',
      bailianRealtime: true,
      recordingOnly: true,
    );
    expect(
      calls.single,
      isMethodCall(
        'start',
        arguments: {'title': 'Interview', 'recordingOnly': true},
      ),
    );
  });

  test(
    'cloud handoff preserves the session and exact commit boundary',
    () async {
      final capture = ProductCaptureGateway(_ChannelBridge());
      final CloudRecordingPort cloud = NativePoCBridge();
      replies['start'] = {
        'state': 'recording',
        'sessionId': 'test',
        'bailianRealtime': true,
      };
      replies['pauseRecording'] = {'state': 'paused', 'committedMs': 123};
      replies['resumeRecording'] = {
        'state': 'recording',
        'cloudStoppedAtSample': 1970,
        'localFromSample': 1970,
      };
      replies['stop'] = {
        'state': 'completed',
        'committedMs': 456,
        'lastCommittedSample': 7301,
      };

      final started = await capture.start(
        title: 'Interview',
        bailianRealtime: true,
      );
      expect(started.bailianRealtime, isTrue);
      // Older snapshots report only whole milliseconds.
      expect((await capture.pause()).committedSamples, 1968);
      await cloud.stopCloudAudio(started.sessionId, useLocal: true);
      final resumed = await capture.resume();
      expect(resumed.cloudStoppedAtSample, 1970);
      expect(resumed.localFromSample, 1970);
      expect((await capture.stop()).committedSamples, 7301);
      expect(calls, [
        isMethodCall(
          'start',
          arguments: {'title': 'Interview', 'bailianRealtime': true},
        ),
        isMethodCall('pauseRecording', arguments: null),
        isMethodCall(
          'stopCloudAudio',
          arguments: {'sessionId': 'test', 'useLocal': true},
        ),
        isMethodCall('resumeRecording', arguments: null),
        isMethodCall('stop', arguments: null),
      ]);
    },
  );

  test(
    'a committed transcript keeps its playback anchor in the timeline',
    () async {
      final TranscriptStore store = _ChannelBridge();
      const wire = {
        'segmentId': 'part',
        'sessionId': 'test',
        'startSample': 16001,
        'endSample': 32002,
        'startMs': 1000,
        'endMs': 2000,
        'text': 'Hello.',
        'rawText': 'Hello',
        'language': 'und',
        'source': 'bailian',
        'modelId': 'test-model',
        'isFinal': true,
      };
      replies['timeline'] = [
        {...wire, 'kind': 'transcript', 'sampleOffset': 16001},
      ];
      await store.commitTranscriptSegment(
        TranscriptSegment.fromMap({...wire, 'directory': directory}),
      );
      final item = (await store.timeline(directory)).single;
      expect(calls, [
        isMethodCall(
          'commitTranscriptSegment',
          arguments: {'directory': directory, 'segment': wire},
        ),
        isMethodCall('timeline', arguments: {'directory': directory}),
      ]);
      expect(item.isBailianFinal, isTrue);
      expect(item.playbackId, 'part');
      expect(item.sampleOffset, 16001);
    },
  );

  test('catch-up inside a committed chunk preserves its file origin', () async {
    final CommittedAudioReader audio = _ChannelBridge();
    replies['committedChunks'] = [
      {
        'directory': directory,
        'sessionId': 'test',
        'path': '$directory/part.pcm',
        'index': 1,
        'startSample': 16000,
        'endSample': 32000,
        'sampleRate': 16000,
      },
    ];
    final chunks = await audio.committedChunks(directory, afterSample: 20001);
    expect(
      calls.single,
      isMethodCall(
        'committedChunks',
        arguments: {'directory': directory, 'afterSample': 20001},
      ),
    );
    final remaining = chunks.single.sliceFrom(20001);
    expect(remaining.fileStartSample, 16000);
    expect(remaining.sampleCount, 11999);
  });

  test(
    'prepared playback keeps the range, speed and anchor without starting',
    () async {
      final PlaybackPort playback = ProductSessionExperienceGateway(
        _ChannelBridge(),
      );
      replies['startPlayback'] = {
        'state': 'paused',
        'anchorId': 'part',
        'durationSamples': 32002,
        'positionSample': 16001,
      };
      final prepared = await playback.startPlayback(
        directory,
        sampleOffset: 16001,
        anchorId: 'part',
        anchorType: 'transcript',
        speed: 1.25,
        endSample: 32002,
        playImmediately: false,
      );
      expect(
        calls.single,
        isMethodCall(
          'startPlayback',
          arguments: {
            'directory': directory,
            'sampleOffset': 16001,
            'anchorId': 'part',
            'anchorType': 'transcript',
            'speed': 1.25,
            'endSample': 32002,
            'playImmediately': false,
          },
        ),
      );
      expect(prepared.isPaused, isTrue);
      expect(prepared.positionSample, 16001);
      expect(prepared.anchorId, 'part');
    },
  );
}
