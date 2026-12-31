part of 'bailian_recording.dart';

/// A single live socket and a bounded, in-memory reorder window. Never
/// touches the original recording, restarts a task or delays native stop.
class _StopDrain {
  _StopDrain(this.task, this.cutoffUs, this.start, this.allowed, this.trace)
    : _next = start;

  final BailianTask task;
  final int cutoffUs, start;
  final bool Function() allowed;
  final _StopTrace? trace;
  final _clockStartUs = DateTime.now().microsecondsSinceEpoch;
  final _elapsed = Stopwatch()..start();
  final _frames = <int, ({Uint8List bytes, int endUs})>{};
  final _arrived = Completer<void>();
  int _next;
  int? _through;
  int? _blocked;
  bool get invalid => _blocked != null;
  Timer? expiry;

  // The legacy timestamp bounds the callback, not the sample clock. For a
  // delayed iOS callback the native tap can certify a tighter upper bound.
  // The format check rejects a mismatched buffer, never infers its timestamp.
  int? _captureBound(Map event, int samples) {
    final callback = event['capturedAtUs'];
    if (callback is! int ||
        callback <= 0 ||
        callback > DateTime.now().microsecondsSinceEpoch) {
      return null;
    }
    if (callback < cutoffUs) return callback;
    final end = event['captureEndUs'];
    final frames = event['inputFrames'];
    final rate = event['inputRate'];
    // A stateful converter can drain previously buffered samples. Check the
    // actual capacity of the iOS output, not a per-tap one-to-one ratio.
    final capacity = event['outputCapacity'];
    if (end is! int ||
        end <= 0 ||
        end > callback ||
        callback - end >= Duration.microsecondsPerSecond ||
        frames is! int ||
        frames <= 0 ||
        frames > 384000 ||
        rate is! int ||
        rate < 8000 ||
        rate > 384000 ||
        capacity is! int ||
        capacity != (frames * (16000 / rate)).ceil() + 32 ||
        samples > capacity) {
      return null;
    }
    return end;
  }

  void accept(int offset, Uint8List pcm, Map event) {
    if (_arrived.isCompleted || offset < _next || _frames.containsKey(offset)) {
      return;
    }
    final count = pcm.length ~/ 2;
    final end = offset + count;
    final bound = _captureBound(event, count);
    trace?.frame(offset, end, event, bound);
    if (bound == null ||
        bound >= cutoffUs ||
        bound < cutoffUs - Duration.microsecondsPerSecond ||
        !_stableClock) {
      _block(
        offset,
        bound == null
            ? 1
            : bound >= cutoffUs
            ? 2
            : 3,
      );
      return;
    }
    if (pcm.isEmpty ||
        pcm.length.isOdd ||
        end - start > 16000 ||
        _frames.length >= 12 ||
        _frames.entries.any(
          (e) => e.key < end && e.key + e.value.bytes.length ~/ 2 > offset,
        )) {
      _block(offset, 4);
      return;
    }
    _frames[offset] = (bytes: pcm, endUs: bound);
    trace?.queued = _frames.length;
    while (_frames.containsKey(_next)) {
      final packet = _frames[_next]!;
      _next += packet.bytes.length ~/ 2;
    }
    _checkArrival();
  }

  void _block(int at, int reason) {
    _blocked = min(_blocked ?? at, at);
    trace?.reject(reason);
    _checkArrival();
  }

  void _checkArrival() {
    if (!_arrived.isCompleted &&
        ((_blocked != null && _next >= _blocked!) ||
            (_through != null && _next >= _through!))) {
      _arrived.complete();
    }
  }

  bool get _stableClock =>
      (DateTime.now().microsecondsSinceEpoch -
              _clockStartUs -
              _elapsed.elapsedMicroseconds)
          .abs() <
      20000;

  // The state event can overtake PCM. The deadline is a wait for evidence,
  // never a tolerance for missing samples.
  Future<void> waitFor(int committed) async {
    _through = committed;
    trace?.pending = max(0, committed - _next);
    _checkArrival();
    if (!_arrived.isCompleted) {
      final watch = Stopwatch()..start();
      await _arrived.future.timeout(
        const Duration(milliseconds: 120),
        onTimeout: () {
          trace?.reason = 5;
        },
      );
      trace?.waitMs = watch.elapsedMilliseconds;
    }
  }

  int sendCommitted(int committed) {
    var cursor = start;
    if (!allowed() || !_stableClock) {
      _block(cursor, 6);
      return cursor;
    }
    var previous = 0;
    while (_frames.containsKey(cursor)) {
      final packet = _frames[cursor]!;
      final end = cursor + packet.bytes.length ~/ 2;
      if (end > committed ||
          end > (_blocked ?? committed) ||
          packet.endUs < previous) {
        _block(cursor, 4);
        break;
      }
      if (!task.ready || !task.send(cursor, packet.bytes)) {
        // A synchronous socket error invokes onClose first. Preserve
        // the more specific cause rather than a generic unclean finish.
        if (trace?.reason == 8) trace?.reason = 7;
        _block(cursor, 7);
        break;
      }
      previous = packet.endUs;
      cursor = end;
    }
    return cursor;
  }

  void release() {
    expiry?.cancel();
    _frames.clear();
    if (!_arrived.isCompleted) _arrived.complete();
  }
}
