import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/session/capture_snapshot.dart';
import '../../domain/timeline/timeline_item.dart';
import '../../domain/timeline/transcription_gap.dart';
import '../../domain/transcript/transcript_segment.dart';
import '../session/recording_ports.dart';
import 'bailian_settings.dart';
import 'bailian_task.dart';
import 'speech_usage.dart';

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

  bool get canUseLocal => localModelReady?.call() == true;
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
    if (_changingSession != null ||
        !snapshot.bailianRealtime ||
        !snapshot.canStop ||
        (useLocal && !canUseLocal)) {
      return;
    }
    _changingSession = id;
    _revokedSession = id;
    _authorizedSession = null;
    if (_active?.id == id) _active!.suspend(requested: true);
    notifyListeners();
    try {
      await bridge.stopCloudAudio(id, useLocal: useLocal);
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
  String get partial => _active?.draft?.text ?? '';

  /// Native history is authoritative. The short live tail bridges the interval
  /// between the sentence ending, the audio watermark, and the next UI read.
  List<TimelineItem> liveTimeline(
    String sessionId,
    List<TimelineItem> history,
  ) {
    final active = _active;
    if (active == null || active.id != sessionId) return history;
    final tail = Map.of(active.recentFinals);
    final draft = active.draft;
    if (draft != null) tail[draft.sampleOffset] = draft;
    if (tail.isEmpty) return history;
    for (final row in history.reversed) {
      if (row.isTranscript && tail[row.sampleOffset]?.eventId == row.eventId) {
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
      _active?.saveFailed ?? _unwrittenGaps.containsKey(_lastClosedDirectory);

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
                final frame = event as Map;
                final samples = frame['pcm'];
                if (frame['sessionId'] == _active?.id &&
                    _authorizedSession == _active?.id &&
                    samples is Uint8List) {
                  _active?.frame(frame['startSample'] as int, samples);
                }
              },
              onError: (Object _) {
                _active?.loseFeed();
              },
            );
  }

  void suspend(String sessionId) {
    final active = _active;
    if (active?.id == sessionId) active!.suspend(requested: true);
  }

  void restoreAfterFailedAction(CaptureSnapshot snapshot) {
    if (_active?.id != snapshot.sessionId) return;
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
    active.advanceWater(
      max(snapshot.committedSamples, snapshot.committedChunk?.endSample ?? 0),
    );
    final localFrom = snapshot.localFromSample;
    if (snapshot.cloudStoppedAtSample != null &&
        _authorizedSession == active.id) {
      _authorizedSession = null;
    }
    if (localFrom != null) active.closeCoverage(localFrom);
    if (terminal) {
      if (_authorizedSession == active.id) _authorizedSession = null;
      _lastClosed = active.id;
      _lastClosedDirectory = active.directory;
      return _finish(
        active,
        min(active.water, localFrom ?? active.water),
        onUnsavedTranscript: onUnsavedTranscript,
      ).whenComplete(() {
        if (_active == active) {
          _active = null;
          notifyListeners();
        }
      });
    }
    if (snapshot.state == 'recording' && _authorizedSession == active.id) {
      if (!active.hold) active.resume();
    } else {
      active.suspend();
      if (snapshot.state == 'paused' || snapshot.state == 'interrupted') {
        active.hold = false;
      }
    }
    return Future.value();
  }

  Future<void> _finish(
    _Recording recording,
    int committed, {
    VoidCallback? onUnsavedTranscript,
  }) async {
    final missing = await recording.end(
      committed,
      onUnsavedTranscript: onUnsavedTranscript,
    );
    if (missing.isNotEmpty) _unwrittenGaps[recording.directory] = missing;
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
  bool running = false, hold = false, rejected = false, saveFailed = false;
  int water = 0, nextSample = 0, failures = 0;
  int _reconnections = 0;
  int? _gapStart;
  int _gapEnd = 0;
  final _tasks = <BailianTask>{};
  BailianTask? current;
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
    running = true;
    _open();
  }

  void _open({bool retry = false}) {
    if (!running || current != null) return;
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
          if (finalSentence) {
            recentFinals[start] = item;
            // The view may stay closed for hours; persisted history is read on return.
            if (recentFinals.length > 32) {
              recentFinals.remove(recentFinals.keys.first);
            }
          }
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
        if (!clean && task.firstSample != null) {
          _gap(max(task.finalEnd, task.firstSample!), task.sentEnd);
        }
        if (current != task) {
          if (!running) _flushGap();
          return;
        }
        current = null;
        _discardOpening();
        draft = null;
        rejected |= credentialsRejected;
        if (running) {
          failures++;
          _setStatus(
            rejected ? BailianStatus.checkSettings : BailianStatus.reconnecting,
          );
          if (!rejected) {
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

  void suspend({bool requested = false}) {
    if (requested) hold = true;
    if (!running && current == null) return;
    running = false;
    _stopTask();
    _flushGap();
    _setStatus(BailianStatus.paused);
  }

  void loseFeed() {
    if (!running) return;
    _stopTask();
    running = false;
    _setStatus(BailianStatus.reconnecting);
  }

  Future<Set<GapRange>> end(
    int committed, {
    VoidCallback? onUnsavedTranscript,
  }) async {
    suspend();
    await Future.wait(_tasks.map((task) => task.done.future).toList());
    _gap(nextSample, committed);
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
