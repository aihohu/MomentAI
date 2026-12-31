import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../system/internal_diagnostics.dart';

/// A local request context. Its presence identifies a summary, including when
/// diagnostics are compiled out. It never goes into a document or an HTTP body.
final class SummaryInvocation {
  SummaryInvocation.start(String runId) {
    if (!internalDiagnostics && !(kDebugMode && observer != null)) return;
    _startUtcMs = DateTime.now().millisecondsSinceEpoch;
    _clock.start();
    _sequence = ++_counter;
    // A stream may finish saving before the first frame has been painted.
    // Keep only a bounded set of recent, as yet unseen runs. Never log IDs.
    if (_unseen.length >= 8) _unseen.remove(_unseen.keys.first);
    _unseen[runId] = this;
    _record('request');
  }

  // Sequence zero and a separate channel distinguish this offline transport
  // check from every real request. It never touches the model, UI or storage.
  SummaryInvocation._probe() {
    _startUtcMs = DateTime.now().millisecondsSinceEpoch;
    _clock.start();
    _record('request');
  }

  static void checkConsole() {
    if (!internalDiagnostics) return;
    SummaryInvocation._probe()
      ..response()
      .._record('visible')
      ..usage(input: 1, output: 2, reasoning: 0, total: 3)
      ..finished()
      ..saved();
  }

  static final _unseen = <String, SummaryInvocation>{};
  static int _counter = 0;
  final _clock = Stopwatch();
  int _sequence = 0;
  int? _startUtcMs;
  int? _finishedAt;
  bool _received = false;
  final _usage = <String, int>{};

  @visibleForTesting
  static void Function(String phase, Map<String, int> values)? observer;

  void _record(String phase) {
    if (!_clock.isRunning) return;
    final values = {
      'sequence': _sequence,
      'elapsedMs': _clock.elapsedMilliseconds,
      ..._usage,
    };
    // Never copy the provider payload, run ID or failure details. A broken
    // console (or test sink) must not fail the request or its local save.
    try {
      if (internalDiagnostics) {
        final line = jsonEncode({
          'phase': phase,
          'startUtcMs': _startUtcMs,
          ...values,
        });
        final channel = _sequence == 0 ? 'probe' : 'summary';
        writeInternalDiagnostic('momentai.$channel $line');
      }
      if (kDebugMode && _sequence != 0) observer?.call(phase, values);
    } catch (_) {
      // Best-effort diagnostics only.
    }
  }

  void response() {
    if (_received) return;
    _received = true;
    _record('response');
  }

  void usage({
    Object? input,
    Object? output,
    Object? reasoning,
    Object? total,
  }) {
    if (!_clock.isRunning) return;
    void accept(String field, Object? value) {
      if (value is int && value >= 0) _usage[field] = value;
    }

    accept('inputTokens', input);
    accept('outputTokens', output);
    accept('reasoningTokens', reasoning);
    accept('totalTokens', total);
  }

  void finished() {
    _finishedAt = _clock.elapsedMilliseconds;
    _record('generated');
  }

  void failed(String runId, {required bool cancelled}) {
    _unseen.remove(runId);
    _record(cancelled ? 'cancelled' : 'failed');
  }

  void saved() => _record('saved');
  void saveFailed() => _record('saveFailed');
}

/// Called by the summary view after painting body text, never by the SSE parser.
void markSummaryVisible(String runId) {
  final trace = SummaryInvocation._unseen.remove(runId);
  if (trace == null) return;
  // Opening an old summary later must not be counted as streaming latency.
  final end = trace._finishedAt;
  if (end == null || trace._clock.elapsedMilliseconds - end < 1000) {
    trace._record('visible');
  }
}
