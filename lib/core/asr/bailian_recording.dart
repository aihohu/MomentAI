import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/session/capture_snapshot.dart';
import '../../domain/timeline/timeline_item.dart';
import '../../domain/timeline/transcription_gap.dart';
import '../../domain/transcript/transcript_segment.dart';
import '../session/recording_ports.dart';
import '../system/internal_diagnostics.dart';
import 'bailian_settings.dart';
import 'bailian_task.dart';
import 'speech_usage.dart';
import 'transcription_provider.dart' show TranscriptPartial;

part 'bailian_fallback.dart';
part 'bailian_stop.dart';
part 'bailian_stop_trace.dart';

enum BailianStatus { connecting, live, reconnecting, checkSettings, paused }

class BailianRecording extends ChangeNotifier {
  BailianRecording(
    this.bridge,
    this.settings, {
    this.connect = connectBailian,
    this.pcmEvents,
    this.localModelReady,
    this.saveUsage,
    this.localWorkerActive,
    this.retryDelay = const Duration(seconds: 1),
    this.fallbackDelay = const Duration(seconds: 3),
  });
  final CloudRecordingPort bridge;
  final BailianSettings settings;
  final Stream<dynamic>? pcmEvents;
  final Future<void> Function(String, SpeechUsage)? saveUsage;
  final bool Function()? localModelReady;
  final bool Function(String sessionId)? localWorkerActive;
  String? _authorizedSession;
  String? _revokedSession;
  String? _changingSession;

  final Duration fallbackDelay;
  PrepareLocal? _prepare;
  void attachFallback(PrepareLocal prepare) => _prepare = prepare;
  bool get hasAutomaticFallback => _active?.fallback != null;
  bool get automaticLocal => _active?.fallback?.active ?? false;
  bool get fallbackExtended => _active?.fallback?.extended ?? false;
  bool get fallbackUnavailable => _active?.fallback?.unavailable ?? false;
  List<LocalWindow> localWindows(String sessionId) {
    final rec = _active;
    if (rec == null || rec.id != sessionId || rec.fallback == null) {
      return const [];
    }
    return List.unmodifiable(rec.fallback!.windows);
  }

  void localFailed(String sessionId) {
    if (_active?.id == sessionId) _active?.fallback?.workerFailed();
  }

  bool get canUseLocal => automaticLocal || localModelReady?.call() == true;
  bool get changingRoute => _changingSession != null;
  bool isAuthorized(String sessionId) => _authorizedSession == sessionId;

  // Grant only from the start action that obtained consent. A new Flutter
  // engine attaching to an existing native recorder has no fresh grant.
  Future<void> authorizeNewRecording(
    CaptureSnapshot snapshot, {
    BailianConnection? confirmedConnection,
  }) {
    final target =
        confirmedConnection ?? (settings.enabled ? settings.connection : null);
    if (target == null ||
        settings.loadFailed ||
        !settings.isConfirmedTarget(target) ||
        snapshot.recordingOnly ||
        snapshot.sessionId == _authorizedSession ||
        snapshot.sessionId == _lastClosed ||
        !snapshot.bailianRealtime ||
        !snapshot.isActiveCapture ||
        snapshot.sessionId.isEmpty ||
        snapshot.sessionId == _revokedSession ||
        snapshot.cloudStoppedAtSample != null) {
      return Future.value();
    }
    _authorizedSession = snapshot.sessionId;
    return _observe(snapshot, grant: target);
  }

  Future<void> stopCloudAudio(
    CaptureSnapshot snapshot, {
    required bool useLocal,
  }) async {
    final id = snapshot.sessionId;
    if ((_active != null && _active!.id != id) ||
        _changingSession != null ||
        !snapshot.bailianRealtime ||
        !snapshot.canStop ||
        (useLocal && !canUseLocal)) {
      return;
    }
    final keepLocal = useLocal || automaticLocal;
    _changingSession = id;
    _revokedSession = id;
    _authorizedSession = null;
    if (_active?.id == id) _active!.suspend(requested: true);
    notifyListeners();
    try {
      await bridge.stopCloudAudio(id, useLocal: keepLocal);
    } finally {
      _changingSession = null;
      notifyListeners();
    }
  }

  final BailianSocketFactory connect;
  final Duration retryDelay;
  _Recording? _active;
  String? _lastClosed;
  String? _lastClosedDirectory;
  final _unwrittenGaps = <String, Set<GapRange>>{};
  final _retrying = <String, Future<List<TimelineItem>>>{};
  StreamSubscription<dynamic>? _frames;

  BailianStatus get status => _active?.status ?? BailianStatus.paused;
  String get partial =>
      _active?.fallback?.interruptedDraft?.text ??
      localPartial?.text ??
      _active?.draft?.text ??
      '';
  TranscriptPartial? get localPartial =>
      automaticLocal && _authorizedSession == _active?.id
      ? _active?.fallback?.draft
      : null;

  void updateLocalPartial(TranscriptPartial value) {
    final active = _active;
    final local = active?.fallback;
    if (active == null ||
        active.id != value.sessionId ||
        !isAuthorized(active.id) ||
        local == null ||
        !local.active ||
        value.startSample < local.windows.last.start ||
        value.endSample <= value.startSample ||
        value.text.trim().isEmpty) {
      return;
    }
    if (active.recentFinals.containsKey(value.startSample)) return;
    local.draft = value;
    // A worker acknowledgement only means audio was consumed. Keep the
    // visible sentence until its replacement covers the same audio.
    final pending = local.interruptedDraft;
    if (pending != null && value.endSample >= pending.endSample) {
      local.interruptedDraft = null;
    }
    notifyListeners();
  }

  void localFinal(TranscriptSegment segment) {
    final rec = _active;
    if (rec == null ||
        segment.sessionId != rec.id ||
        segment.directory != rec.directory ||
        !segment.isFinal ||
        rec.fallback == null) {
      return;
    }
    final route = rec.fallback!;
    if (route.draft?.startSample == segment.startSample) route.draft = null;
    if (route.drainingDraft?.startSample == segment.startSample) {
      route.drainingDraft = null;
    }
    rec.rememberFinal(
      TimelineItem.fromMap({
        ...segment.toMap(),
        'kind': 'transcript',
        'sampleOffset': segment.startSample,
      }),
    );
    final pending = route.interruptedDraft;
    if (pending != null && segment.endSample >= pending.endSample) {
      route.interruptedDraft = null;
    }
    notifyListeners();
  }

  void localDrained(String id, int end) {
    final route = _active?.fallback;
    final pending = route?.drainingDraft;
    if (_active?.id != id || pending == null || pending.endSample > end) return;
    route!.drainingDraft = null;
    notifyListeners();
  }

  /// Native history is authoritative. The short live tail bridges the interval
  /// between the sentence ending, the audio watermark, and the next UI read.
  List<TimelineItem> liveTimeline(
    String sessionId,
    List<TimelineItem> history,
  ) {
    final active = _active;
    if (active == null || active.id != sessionId) return history;
    final tail = Map.of(active.recentFinals);
    final route = active.fallback;
    final interrupted = route?.interruptedDraft;
    if (interrupted != null && route!.active) {
      // A long cloud preview may become several shorter local sentences.
      // Swap them in together, without flashing just the first sentence.
      // Only defer new overlapping text, never prior history or annotations.
      final start = route.windows.last.start;
      bool replacing(TimelineItem row) =>
          row.isTranscript &&
          !row.isBailianFinal &&
          row.sampleOffset >= start &&
          row.endSample > interrupted.sampleOffset &&
          row.endSample < interrupted.endSample;
      tail.removeWhere((_, row) => replacing(row));
      if (history.any(replacing)) {
        history = history.where((row) => !replacing(row)).toList();
      }
    }
    final draft = interrupted ?? active.draft;
    if (draft != null) tail[draft.sampleOffset] ??= draft;
    final local = interrupted == null ? localPartial : null;
    final draining = active.fallback?.drainingDraft;
    for (final part in [draining, local].nonNulls) {
      tail[part.startSample] ??= TimelineItem.fromMap({
        'kind': 'transcript',
        'type': 'liveDraft',
        'sampleOffset': part.startSample,
        'endSample': part.endSample,
        'segmentId': 'local_${sessionId}_${part.startSample}',
        'text': part.text,
      });
    }
    if (tail.isEmpty) return history;
    for (final row in history.reversed) {
      if (row.isTranscript &&
          (row.sampleOffset == local?.startSample ||
              row.sampleOffset == draining?.startSample ||
              row.sampleOffset == interrupted?.sampleOffset ||
              tail[row.sampleOffset]?.eventId == row.eventId)) {
        if (row.sampleOffset == local?.startSample) {
          active.fallback?.draft = null;
        }
        if (row.sampleOffset == draining?.startSample) {
          active.fallback?.drainingDraft = null;
        }
        if (row.sampleOffset == interrupted?.sampleOffset) {
          active.fallback?.interruptedDraft = null;
        }
        tail.remove(row.sampleOffset);
        active.recentFinals.remove(row.sampleOffset);
      }
      if (tail.isEmpty) return history;
    }
    final pending = tail.values.toList()
      ..sort((a, b) => a.sampleOffset.compareTo(b.sampleOffset));
    var i = 0;
    final merged = <TimelineItem>[];
    for (final row in history) {
      while (i < pending.length && pending[i].sampleOffset < row.sampleOffset) {
        merged.add(pending[i++]);
      }
      merged.add(row);
    }
    return merged..addAll(pending.skip(i));
  }

  (int, int)? get missingRange {
    final active = _active;
    final start = active?._gapStart;
    if (active == null || start == null || active.water <= start) return null;
    return (start, min(active.water, active._gapEnd));
  }

  bool get saveFailed =>
      _active?.saveFailed == true ||
      _unwrittenGaps.containsKey(_active?.directory ?? _lastClosedDirectory);

  void rememberUnwrittenGap(String directory, GapRange gap) {
    if (gap.start < gap.end) {
      (_unwrittenGaps[directory] ??= <GapRange>{}).add(gap);
    }
  }

  // If even the gap event could not be saved, keep its coordinates (never
  // audio or text) until storage recovers. Detail, AI and local ASR must all
  // observe the same incomplete timeline while retrying the native write.
  Future<List<TimelineItem>> readTimeline(String directory) {
    final missing = _unwrittenGaps[directory];
    if (missing == null) return bridge.timeline(directory);
    return _retrying.putIfAbsent(
      directory,
      () => _retryGaps(directory, missing).whenComplete(() {
        _retrying.remove(directory);
      }),
    );
  }

  Future<List<TimelineItem>> _retryGaps(
    String directory,
    Set<GapRange> missing,
  ) async {
    final saved = await bridge.timeline(directory);
    final gaps = TranscriptionGapIndex(saved);
    final rows = saved.toList();
    for (final gap in missing.toList()) {
      if (gaps.originals.containsKey(gap) ||
          gaps.uncovered(gap, saved).isEmpty) {
        missing.remove(gap);
        continue;
      }
      try {
        await _commitGap(bridge, directory, gap);
        missing.remove(gap);
      } catch (_) {
        // Keep the gap visible even if native storage is still unavailable.
      }
      final index = rows.indexWhere((r) => r.sampleOffset > gap.start);
      rows.insert(
        index < 0 ? rows.length : index,
        TimelineItem.fromMap({
          'type': cloudGapEventType,
          'sampleOffset': gap.start,
          'payload': {'fromSample': gap.start, 'toSample': gap.end},
        }),
      );
    }
    if (missing.isEmpty) _unwrittenGaps.remove(directory);
    return rows;
  }

  void listen() {
    if (pcmEvents == null && !Platform.isAndroid && !Platform.isIOS) return;
    _frames ??=
        (pcmEvents ??
                const EventChannel(
                  'org.hohu.momentai.poc/live_pcm',
                ).receiveBroadcastStream())
            .listen(
              (event) {
                final active = _active;
                if (active == null ||
                    event is! Map ||
                    event['sessionId'] != active.id) {
                  return;
                }
                final samples = event['pcm'], offset = event['startSample'];
                if (samples is! Uint8List || offset is! int) return;
                final drain = active._stopDrain;
                if (drain != null) {
                  drain.accept(offset, samples, event);
                } else if (_authorizedSession == active.id) {
                  if (internalDiagnostics && active.running) {
                    active._lastFrame = _StopTrace.describe(
                      offset,
                      offset + samples.length ~/ 2,
                      event,
                      event['capturedAtUs'] is int
                          ? event['capturedAtUs'] as int
                          : null,
                    );
                  }
                  active.frame(offset, samples);
                }
              },
              onError: (Object _) {
                _active?.loseFeed();
              },
            );
  }

  /// Stop capture immediately. Only a live, already authorized task can drain.
  /// A pause or revoking cloud access still closes the socket synchronously.
  void beginStop(String sessionId, int cutoffUs) {
    final active = _active;
    if (active == null || active.id != sessionId) return;
    final target = active.config;
    if (target == null || !isAuthorized(sessionId)) {
      active.suspend(requested: true);
      return;
    }
    active.beginStop(
      cutoffUs,
      () =>
          _active == active &&
          _revokedSession != sessionId &&
          (target.temporarySelection || settings.enabled) &&
          settings.isConfirmedTarget(target),
    );
  }

  void suspend(String sessionId) {
    final active = _active;
    if (active?.id == sessionId) {
      active!.suspend(requested: true, userAction: true);
    }
  }

  void restoreAfterFailedAction(CaptureSnapshot snapshot) {
    if (_active?.id != snapshot.sessionId) return;
    if (_active?._stopDrain != null) _active!.suspend();
    _active?.hold = false;
    unawaited(observe(snapshot));
  }

  /// Audio gating is synchronous even while text from an earlier task drains.
  /// On stop, report unsaved sentences once, after all retries are exhausted.
  Future<void> observe(
    CaptureSnapshot snapshot, {
    VoidCallback? onUnsavedTranscript,
  }) => _observe(snapshot, onUnsavedTranscript: onUnsavedTranscript);

  Future<void> _observe(
    CaptureSnapshot snapshot, {
    BailianConnection? grant,
    VoidCallback? onUnsavedTranscript,
  }) {
    if (!snapshot.bailianRealtime ||
        snapshot.sessionId.isEmpty ||
        snapshot.sessionId == _lastClosed) {
      return Future.value();
    }
    final terminal = !snapshot.isActiveCapture;
    var rec = _active;
    if (rec?.id != snapshot.sessionId) {
      if (terminal) return Future.value();
      if (rec != null && rec.id != _lastClosed) {
        unawaited(_finish(rec, rec.water));
      }
      rec = _Recording(
        snapshot.sessionId,
        snapshot.directory,
        bridge,
        grant,
        connect,
        retryDelay,
        saveUsage,
        notifyListeners,
      );
      _active = rec;
      // Android may recreate Flutter while its native recorder keeps running.
      // Existing final captions and closed gaps already cover the old prefix.
      final coveredThrough = min(
        snapshot.committedSamples,
        snapshot.localFromSample ?? snapshot.committedSamples,
      );
      if (coveredThrough > 0) rec.rejoin(coveredThrough);
    }
    final active = rec!;
    // A native snapshot may precede the user-authorized start reply.
    active.config ??= grant;
    final prepare = _prepare;
    // Temporary Bailian selections are offered when the chosen on-device
    // model is missing. They have no authorized automatic switching path.
    if (grant != null &&
        !grant.temporarySelection &&
        settings.autoFallback &&
        prepare != null) {
      final wasEnabled = settings.enabled;
      active.fallback ??= _LocalFallback(
        active,
        prepare,
        () =>
            _active == active &&
            isAuthorized(active.id) &&
            (!wasEnabled || settings.enabled) &&
            settings.isConfirmedTarget(grant),
        fallbackDelay,
        localWorkerActive,
      );
    }
    active.advanceWater(
      max(snapshot.committedSamples, snapshot.committedChunk?.endSample ?? 0),
    );
    final localFrom = snapshot.localFromSample;
    if (snapshot.cloudStoppedAtSample != null &&
        _authorizedSession == active.id) {
      _authorizedSession = null;
    }
    if (localFrom != null) {
      active.fallback?.closeAt(localFrom);
      active.closeCoverage(localFrom);
    }
    if (terminal) {
      final authorized = _authorizedSession == active.id;
      if (authorized) _authorizedSession = null;
      _lastClosed = active.id;
      _lastClosedDirectory = active.directory;
      return _finish(
        active,
        min(active.water, localFrom ?? active.water),
        normalStop:
            authorized &&
            snapshot.state == 'completed' &&
            snapshot.directory == active.directory &&
            snapshot.committedSamples == active.water &&
            localFrom == null &&
            snapshot.cloudStoppedAtSample == null &&
            active.hold,
        onUnsavedTranscript: onUnsavedTranscript,
      ).whenComplete(() {
        if (_active == active) {
          _active = null;
          notifyListeners();
        }
      });
    }
    if (snapshot.state == 'finalizing' &&
        _authorizedSession == active.id &&
        localFrom == null &&
        snapshot.directory == active.directory) {
      // Android's notification can stop capture without a Flutter action.
      // Its one-shot cutoff must never replace an earlier in-app stop.
      final native = snapshot.captureStoppedAtUs;
      if (!active.hold && native != null) {
        final age = DateTime.now().microsecondsSinceEpoch - native;
        if (age >= 0 && age <= Duration.microsecondsPerSecond) {
          beginStop(active.id, native);
        }
      }
      if (native != null && native > 0) active._trace?.nativeStopUs = native;
      // A state event can overtake PCM on the other platform channel.
      if (active._stopDrain != null) return Future.value();
    }
    if (snapshot.state == 'recording' && _authorizedSession == active.id) {
      if (!active.hold) active.resume();
    } else {
      active.suspend();
      if (snapshot.state == 'paused' || snapshot.state == 'interrupted') {
        active.hold = false;
        active._stoppingTask = null;
      }
    }
    return Future.value();
  }

  Future<void> _finish(
    _Recording recording,
    int committed, {
    bool normalStop = false,
    VoidCallback? onUnsavedTranscript,
  }) async {
    final missing = await recording.end(
      committed,
      normalStop: normalStop,
      onUnsavedTranscript: onUnsavedTranscript,
    );
    for (final gap in missing) {
      rememberUnwrittenGap(recording.directory, gap);
    }
  }

  @override
  void dispose() {
    unawaited(_frames?.cancel());
    final active = _active;
    _active = null;
    active?.detach();
    super.dispose();
  }
}

Future<void> _commitGap(
  TranscriptStore bridge,
  String directory,
  GapRange range,
) => bridge.commitStage1Event(
  directory,
  type: cloudGapEventType,
  sampleOffset: range.start,
  payload: {'fromSample': range.start, 'toSample': range.end},
);

typedef _PendingWrite = ({
  GapRange range,
  Future<void> Function() write,
  bool isTranscript,
});

class _Recording {
  _Recording(
    this.id,
    this.directory,
    this.bridge,
    this.config,
    this.connect,
    this.retryDelay,
    this.saveUsage,
    this.changed,
  );
  final String id;
  final String directory;
  final TranscriptStore bridge;
  BailianConnection? config;
  final BailianSocketFactory connect;
  final Duration retryDelay;
  final Future<void> Function(String, SpeechUsage)? saveUsage;
  Future<void> _usageWrites = Future.value();
  VoidCallback changed;
  BailianStatus status = BailianStatus.paused;
  TimelineItem? draft;
  final recentFinals = <int, TimelineItem>{};

  void rememberFinal(TimelineItem item) {
    recentFinals[item.sampleOffset] = item;
    // The view may stay closed for hours. Persisted history is read on return.
    if (recentFinals.length > 32) recentFinals.remove(recentFinals.keys.first);
  }

  bool running = false, hold = false, rejected = false, saveFailed = false;
  int water = 0, nextSample = 0, failures = 0;
  int _reconnections = 0;
  int? _gapStart;
  int _gapEnd = 0;
  final _tasks = <BailianTask>{};
  BailianTask? current;
  BailianTask? _stoppingTask;
  _StopDrain? _stopDrain;
  _StopTrace? _trace;
  Map<String, int>? _lastFrame;
  int _sentSamples = 0, _sentThrough = 0;
  _LocalFallback? fallback;
  Timer? _retry;
  // Only the initial handshake may buffer up to one second. Reconnection
  // starts with fresh microphone input and never replays offline audio.
  final _openingFrames = <(int, Uint8List)>[];
  bool _bufferOpening = true;
  int _openingSamples = 0;
  final _pendingWrites = <_PendingWrite>[];
  final _failedWrites = <_PendingWrite>[];
  Future<void> _writes = Future.value();

  void rejoin(int savedThrough) {
    nextSample = savedThrough;
    _queue((start: 0, end: savedThrough), () async {
      final timeline = await bridge.timeline(directory);
      var covered = 0;
      for (final item in timeline) {
        if (item.isTranscript) covered = max(covered, item.endSample);
        if (item.type == cloudGapEventType && item.payload['toSample'] is int) {
          covered = max(covered, item.payload['toSample'] as int);
        }
      }
      if (savedThrough > covered) {
        await _commitGap(bridge, directory, (
          start: covered,
          end: savedThrough,
        ));
      }
    });
  }

  void resume() {
    if (running) return;
    _stoppingTask = null;
    running = true;
    fallback?.resume();
    _open();
  }

  void _open({bool retry = false, bool returning = false}) {
    if (!running || current != null) return;
    final route = fallback;
    if (route?.active == true && !returning) return;
    if (route != null && !route.allowed()) return;
    final target = config;
    if (rejected || target == null) {
      _setStatus(BailianStatus.checkSettings);
      return;
    }
    _setStatus(
      failures == 0 ? BailianStatus.connecting : BailianStatus.reconnecting,
    );
    late final BailianTask task;
    task = BailianTask(
      recordingId: id,
      retryIndex: retry ? ++_reconnections : null,
      onUsage: saveUsage == null
          ? null
          : (entry) {
              // This sidecar is independent of PCM capture and transcript commits.
              _usageWrites = _usageWrites
                  .then((_) => saveUsage!(directory, entry))
                  .catchError((Object _) {});
            },
      onReady: () {
        if (current != task || !running) return;
        if (route != null && !route.allowed()) {
          suspend(requested: true);
          return;
        }
        route?.cloudReady(retry: retry);
        for (final (start, bytes) in _openingFrames.toList()) {
          if (!task.send(start, bytes)) _gap(start, start + bytes.length ~/ 2);
        }
        _clearOpening();
        if (task.ready) _setStatus(BailianStatus.live);
      },
      onSentence: (start, end, text, finalSentence) {
        if (current == task || finalSentence) {
          final item = TimelineItem.fromMap({
            'kind': 'transcript',
            'type': finalSentence ? 'transcript' : 'liveDraft',
            'sampleOffset': start,
            'endSample': end,
            'segmentId': 'bailian_${id}_$start',
            'text': text,
          });
          if (finalSentence) rememberFinal(item);
          if (current == task) draft = finalSentence ? null : item;
          changed();
        }
        if (finalSentence) {
          final segment = TranscriptSegment(
            segmentId: 'bailian_${id}_$start',
            sessionId: id,
            directory: directory,
            startSample: start,
            endSample: end,
            text: text,
            rawText: text,
            language: 'und',
            source: 'bailian',
            modelId: target.modelId,
            isFinal: true,
          );
          _queue(
            (start: start, end: end),
            () => bridge.commitTranscriptSegment(segment),
            isTranscript: true,
          );
        }
      },
      onClose: ({required clean, required credentialsRejected}) {
        _tasks.remove(task);
        if (internalDiagnostics) {
          _sentSamples += task.sentSamples;
          _sentThrough = max(_sentThrough, task.sentEnd);
          if (task == current ||
              task == _stoppingTask ||
              task.sentEnd >= nextSample) {
            _trace?.clean = clean;
            if (!clean && _trace?.reason == 0) _trace?.reason = 8;
          }
        }
        if (_stopDrain?.task == task) _releaseDrain();
        if (!clean && _stoppingTask == task) _stoppingTask = null;
        if (!clean && task.firstSample != null) {
          _gap(max(task.finalEnd, task.firstSample!), task.sentEnd);
        }
        if (current != task) {
          if (!running) _flushGap();
          return;
        }
        current = null;
        _discardOpening();
        if (running && route != null && !route.unavailable && draft != null) {
          route.interruptedDraft = draft;
        }
        draft = null;
        rejected |= credentialsRejected;
        if (running) {
          failures++;
          _setStatus(
            rejected ? BailianStatus.checkSettings : BailianStatus.reconnecting,
          );
          fallback?.connectionFailed(timedOut: task.timedOut);
          if (!rejected && fallback?.active != true) {
            _retry = Timer(
              retryDelay * (1 << min(failures - 1, 4)),
              () => _open(retry: true),
            );
          }
        }
      },
    );
    _tasks.add(task);
    current = task;
    unawaited(task.open(target, connect));
  }

  void frame(int start, Uint8List bytes) {
    if (bytes.isEmpty || bytes.length.isOdd || start < nextSample) return;
    // The native recorder can still have packets in flight after a user
    // action. Reconcile against committed audio, never forward those packets.
    if (_stoppingTask != null) return;
    if (fallback?.active == true) {
      nextSample = start + bytes.length ~/ 2;
      return;
    }
    if (start > nextSample) {
      // Joining two discontinuous microphone ranges on the same connection
      // would shift every following sentence to the wrong playback position.
      if (current?.firstSample != null || _openingFrames.isNotEmpty) {
        _stopTask();
      }
      _gap(nextSample, start);
      if (running && current == null && !(_retry?.isActive ?? false)) _open();
    }
    final end = start + bytes.length ~/ 2;
    nextSample = end;
    final task = current;
    if (running && task != null && task.ready && task.send(start, bytes)) {
      failures = 0;
      fallback?.cloudProgress(task);
      _flushGap();
    } else if (running &&
        task != null &&
        _bufferOpening &&
        _openingSamples + end - start <= 16000) {
      _openingFrames.add((start, bytes));
      _openingSamples += end - start;
    } else {
      _discardOpening();
      _gap(start, end);
    }
  }

  void closeCoverage(int boundary) {
    if (nextSample < boundary) {
      _gap(nextSample, boundary);
      nextSample = boundary;
    }
    _flushGap();
  }

  void _clearOpening() {
    _openingFrames.clear();
    _openingSamples = 0;
    _bufferOpening = false;
  }

  void _discardOpening() {
    if (_openingFrames.isNotEmpty) {
      final last = _openingFrames.last;
      _gap(_openingFrames.first.$1, last.$1 + last.$2.length ~/ 2);
    }
    _clearOpening();
  }

  void _stopTask() {
    final task = current;
    current = null;
    _retry?.cancel();
    _discardOpening();
    draft = null;
    task?.finish();
  }

  void beginStop(int cutoffUs, bool Function() allowed) {
    if (_stopDrain != null) return;
    if (internalDiagnostics) _trace = _StopTrace(cutoffUs, _lastFrame);
    final task = current;
    if (!running ||
        hold ||
        fallback?.active == true ||
        task == null ||
        !task.ready ||
        _openingFrames.isNotEmpty ||
        (task.firstSample != null && task.sentEnd != nextSample)) {
      _trace?.reason = 9;
      suspend(requested: true);
      return;
    }
    hold = true;
    running = false;
    _retry?.cancel();
    fallback?.suspend();
    final drain = _stopDrain = _StopDrain(
      task,
      cutoffUs,
      nextSample,
      allowed,
      _trace,
    );
    // A failed native stop or missing terminal event cannot keep a task alive.
    drain.expiry = Timer(const Duration(seconds: 2), () {
      if (_stopDrain == drain) {
        _trace?.reason = 11;
        suspend();
      }
    });
  }

  void _releaseDrain() {
    _stopDrain?.release();
    _stopDrain = null;
  }

  void suspend({bool requested = false, bool userAction = false}) {
    _releaseDrain();
    fallback?.suspend();
    if (requested) hold = true;
    if (!running && current == null) return;
    final task = current;
    if (userAction &&
        task != null &&
        task.ready &&
        task.firstSample != null &&
        task.sentEnd == nextSample &&
        _gapStart == null) {
      _stoppingTask = task;
    }
    running = false;
    _stopTask();
    _flushGap();
    _setStatus(BailianStatus.paused);
  }

  void loseFeed() {
    if (_stopDrain != null) suspend();
    if (!running) return;
    fallback?.suspend();
    _stopTask();
    running = false;
    _setStatus(BailianStatus.reconnecting);
  }

  Future<Set<GapRange>> end(
    int committed, {
    required bool normalStop,
    VoidCallback? onUnsavedTranscript,
  }) async {
    fallback?.closeAt(committed);
    final drain = _stopDrain;
    if (_trace?.reason == 0 &&
        (!normalStop || drain == null || committed < nextSample)) {
      _trace?.reason = 12;
    }
    if (normalStop && drain != null && committed >= nextSample) {
      await drain.waitFor(committed);
      if (_stopDrain == drain &&
          current == drain.task &&
          drain.task.ready &&
          nextSample == drain.start) {
        nextSample = drain.sendCommitted(committed);
        if (!drain.invalid &&
            drain.task.firstSample != null &&
            drain.task.sentEnd == nextSample &&
            _gapStart == null) {
          _stoppingTask = drain.task;
        }
      }
    }
    suspend();
    await Future.wait(_tasks.map((task) => task.done.future).toList());
    // Only a clean, user-initiated stop may leave a sub-frame capture tail.
    // Never suppress gaps from a dropped socket, failed write or earlier audio.
    const maxStopTail = 20 * 16; // 20 ms at 16 kHz.
    if (!normalStop ||
        _stoppingTask?.sentEnd != nextSample ||
        committed - nextSample > maxStopTail) {
      _gap(nextSample, committed);
    }
    _flushGap();
    advanceWater(committed);
    await Future.wait([_writes, _usageWrites]);
    final missing = <GapRange>{};
    var unsavedTranscript = false;
    for (final item in _failedWrites) {
      try {
        // Both native stores upsert by segment id. Retrying here cannot add
        // another copy if only the acknowledgement was lost.
        await item.write();
      } catch (_) {
        if (item.isTranscript) unsavedTranscript = true;
        missing.add(item.range);
      }
    }
    // A final may straddle an interrupted recording's committed audio limit.
    for (final item in _pendingWrites) {
      if (item.range.start < committed) {
        missing.add((start: item.range.start, end: committed));
      }
    }
    _trace?.report(committed, _sentThrough, _sentSamples, missing.length);
    for (final gap in missing.toList()) {
      try {
        await _commitGap(bridge, directory, gap);
        missing.remove(gap);
      } catch (_) {
        // The next read will retry just these coordinates.
      }
    }
    if (unsavedTranscript) onUnsavedTranscript?.call();
    return missing;
  }

  void detach() {
    _releaseDrain();
    fallback?.suspend();
    changed = () {};
    running = false;
    _retry?.cancel();
    for (final task in _tasks.toList()) {
      task.abort();
    }
  }

  void _setStatus(BailianStatus value) {
    if (status == value) return;
    status = value;
    changed();
  }

  void _gap(int start, int end) {
    if (end <= start) return;
    if (_gapStart != null && (start > _gapEnd || end < _gapStart!)) _flushGap();
    _gapStart = min(start, _gapStart ?? start);
    _gapEnd = max(end, _gapEnd);
  }

  void _flushGap() {
    final start = _gapStart, end = _gapEnd;
    if (start == null) return;
    _gapStart = null;
    _gapEnd = 0;
    if (end <= start) return;
    final range = (start: start, end: end);
    _queue(range, () => _commitGap(bridge, directory, range));
  }

  void _queue(
    GapRange range,
    Future<void> Function() write, {
    bool isTranscript = false,
  }) {
    _pendingWrites.add((
      range: range,
      write: write,
      isTranscript: isTranscript,
    ));
    advanceWater(water);
  }

  void advanceWater(int committed) {
    water = max(water, committed);
    if (fallback?.active == true) nextSample = max(nextSample, water);
    final ready = _pendingWrites
        .where((item) => item.range.end <= water)
        .toList();
    _pendingWrites.removeWhere((item) => item.range.end <= water);
    for (final item in ready) {
      _writes = _writes
          .then((_) async {
            try {
              await item.write();
            } catch (_) {
              await Future<void>.delayed(const Duration(milliseconds: 120));
              await item.write();
            }
          })
          .catchError((Object _) {
            _failedWrites.add(item);
            saveFailed = true;
            changed();
          });
    }
  }
}
