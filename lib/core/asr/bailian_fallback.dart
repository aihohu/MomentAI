part of 'bailian_recording.dart';

/// Automatic handovers are scoped to one authorized recording. A manual
/// revocation always wins and uses the existing native, one-way handover.
typedef LocalWindow = ({int start, int? end});
typedef PrepareLocal =
    Future<bool> Function(String sessionId, String directory);

class _LocalFallback {
  _LocalFallback(
    this.rec,
    this.prepare,
    this.allowed,
    this.grace,
    this.workerActive,
  );

  final _Recording rec;
  final PrepareLocal prepare;
  final bool Function() allowed;
  final Duration grace;
  final bool Function(String)? workerActive;
  static const _probeInterval = Duration(seconds: 10);
  static const _normalStability = Duration(seconds: 30);
  static const _extendedStability = Duration(minutes: 5);
  static const _resetAfterSamples = 5 * 60 * 16000;
  // Bound local catch-up work even if the cloud went silent for minutes.
  static const _catchUpSamples = 60 * 16000;
  final windows = <LocalWindow>[];
  TranscriptPartial? draft;
  // Display only. Hold a sentence across handover until its replacement
  // arrives. Neither buffer is persisted, sent or used for AI.
  TimelineItem? interruptedDraft;
  TranscriptPartial? drainingDraft;

  Timer? _takeover;
  Timer? _probe;
  int _generation = 0;
  int _successes = 0;
  int _dropouts = 0;
  int _takeovers = 0;
  int? _healthySince;
  bool _preparing = false;
  bool unavailable = false;

  bool get active => windows.isNotEmpty && windows.last.end == null;
  bool get extended => _takeovers >= 5;
  bool get _eligible => rec.running && !rec.hold && allowed();

  void connectionFailed({required bool timedOut}) {
    if (!_eligible) return;
    _healthySince = null;
    if (active) {
      _successes = 0;
      _scheduleProbe();
      return;
    }
    if (unavailable || _preparing) return;
    // A task briefly accepting one packet must not postpone takeover forever.
    _dropouts++;
    if (rec.rejected || timedOut || _dropouts >= 3) {
      _takeover?.cancel();
      unawaited(_start(_generation));
    } else if (_takeover?.isActive != true) {
      _takeover = Timer(grace, () => unawaited(_start(_generation)));
    }
  }

  void cloudProgress(BailianTask task) {
    final since = _healthySince ??= task.firstSample ?? task.sentEnd;
    if (task.sentEnd - since >= 30 * 16000) _dropouts = 0;
    if (task.sentEnd - since >= _resetAfterSamples) _takeovers = 0;
  }

  Future<void> _start(int generation) async {
    if (!_eligible || active || rec.current?.ready == true) return;
    _preparing = true;
    var started = false;
    try {
      started = await prepare(rec.id, rec.directory);
    } catch (_) {
      // The selected model may have been removed or unavailable at startup.
    }
    if (generation != _generation) return;
    _preparing = false;
    if (!_eligible || rec.current?.ready == true) return;
    if (!started) {
      unavailable = true;
      interruptedDraft = null;
      rec.changed();
      return;
    }

    rec._stopTask();
    final start = _claimSuffix(max(rec.water, rec.nextSample));
    if (start >= (interruptedDraft?.endSample ?? 0)) interruptedDraft = null;
    rec.nextSample = max(start, rec.nextSample);
    windows.add((start: start, end: null));
    _takeovers++;
    _successes = 0;
    _scheduleProbe();
    rec.changed();
  }

  int _claimSuffix(int through) {
    // A short outage can span several committed files. Recover only the
    // unconfirmed suffix from local PCM, never an isolated older gap or a
    // previous on-device interval. Longer gaps keep the normal repair path.
    final floor = max(through - _catchUpSamples, windows.lastOrNull?.end ?? 0);
    final suffix = rec._gapEnd == rec.nextSample ? rec._gapStart : null;
    final start = max(floor, suffix ?? rec.nextSample);
    if (rec._gapStart != null) rec._gapEnd = min(rec._gapEnd, start);
    if (rec.nextSample < start) rec._gap(rec.nextSample, start);
    rec._flushGap();
    return start;
  }

  void _scheduleProbe() {
    if (!_eligible || !active || rec.rejected) return;
    _probe?.cancel();
    final delay = _successes > 0
        ? _probeInterval
        : rec.retryDelay * (1 << min(4, max(0, rec.failures - 1)));
    final token = _generation;
    _probe = Timer(delay, () => unawaited(_check(token)));
  }

  Future<void> _check(int token) async {
    if (token != _generation || !_eligible || !active || rec.rejected) return;
    // Ten seconds between successful transport checks. Start a real ASR
    // task after 30 seconds, or 5 minutes following the fifth takeover.
    // No run-task, microphone data, audio replay or third-party ping for probes.
    final required = extended ? _extendedStability : _normalStability;
    if (_probeInterval * _successes >= required) {
      rec._open(retry: true, returning: true);
      return;
    }
    try {
      final socket = await rec.connect(rec.config!);
      socket.listen(null, onError: (Object _) {});
      unawaited(socket.close().catchError((Object _) {}));
      if (token != _generation || !_eligible) return;
      _successes++;
      rec.failures = 0;
    } catch (error) {
      if (token != _generation || !_eligible) return;
      _successes = 0;
      rec.failures++;
      if (BailianTask.handshakeCode(error) != null) {
        rec.rejected = true;
        rec._setStatus(BailianStatus.checkSettings);
        return;
      }
    }
    _scheduleProbe();
  }

  void resume() {
    if (active) {
      rec._setStatus(
        rec.rejected ? BailianStatus.checkSettings : BailianStatus.reconnecting,
      );
      _scheduleProbe();
    } else if (rec.rejected) {
      connectionFailed(timedOut: false);
    }
  }

  void suspend() {
    _generation++;
    interruptedDraft = null;
    _healthySince = null;
    _preparing = false;
    _takeover?.cancel();
    _probe?.cancel();
    _successes = 0;
  }

  void closeAt(int boundary) {
    if (!active) return;
    draft = null;
    final start = windows.last.start;
    windows.last = (start: start, end: max(start, boundary));
    rec.nextSample = max(rec.nextSample, boundary);
  }

  void cloudReady({required bool retry}) {
    // A retry can win the grace timer or race local model startup. Queue
    // only the unsent/unconfirmed suffix, without changing the live route
    // or the number of actual takeovers.
    if (retry &&
        !active &&
        !unavailable &&
        rec._gapStart != null &&
        rec._gapEnd == rec.nextSample) {
      final end = rec.nextSample;
      final start = _claimSuffix(end);
      if (start < end) windows.add((start: start, end: end));
    }
    if (active && workerActive?.call(rec.id) == true) drainingDraft = draft;
    suspend();
    unavailable = false;
    closeAt(max(rec.nextSample, rec.water));
  }

  void workerFailed() {
    if (!active) return;
    suspend();
    closeAt(max(rec.nextSample, rec.water));
    unavailable = true;
    if (_eligible && !rec.rejected) rec._open(retry: true);
    rec.changed();
  }
}
