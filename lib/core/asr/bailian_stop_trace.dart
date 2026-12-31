part of 'bailian_recording.dart';

/// Opt-in console only. No session, provider data, PCM, or free-form fields.
class _StopTrace {
  _StopTrace(this.stopUs, Map<String, int>? latest) {
    if (latest != null) _last.addAll(latest);
  }

  final int stopUs;
  int? nativeStopUs;
  int reason = 0, queued = 0, rejected = 0, waitMs = 0, pending = 0;
  bool? clean;
  final _last = <String, int>{};

  // Keep only the outermost frame. Event maps also contain the microphone
  // bytes and must never be retained by diagnostic code.
  static Map<String, int> describe(int start, int end, Map event, int? bound) {
    final values = <String, int>{'frameStart': start, 'frameEnd': end};
    void add(String key, Object? value) {
      if (value is int && value > 0) values[key] = value;
    }

    add('callbackUs', event['capturedAtUs']);
    add('capturedAtUs', bound);
    add('captureEndUs', event['captureEndUs']);
    add('inputFrames', event['inputFrames']);
    add('rate', event['inputRate']);
    add('capacity', event['outputCapacity']);
    return values;
  }

  void frame(int start, int end, Map event, int? bound) {
    if (end < (_last['frameEnd'] ?? 0)) return;
    _last
      ..clear()
      ..addAll(describe(start, end, event, bound));
  }

  void reject(int code) {
    rejected++;
    if (reason == 0) reason = code;
  }

  void report(int committed, int sentEnd, int sent, int failedWrites) {
    final values = {
      'stopUs': stopUs,
      'nativeStopUs': ?nativeStopUs,
      ..._last,
      'committed': committed,
      'sentEnd': sentEnd,
      'sentSamples': sent,
      'queued': queued,
      'rejected': rejected,
      'pending': pending,
      'waitMs': waitMs,
      'failedWrites': failedWrites,
      if (clean != null) 'taskClean': clean! ? 1 : 0,
      'reason': failedWrites > 0 ? 10 : reason,
    };
    writeInternalDiagnostic('momentai.stop ${jsonEncode(values)}');
  }
}
