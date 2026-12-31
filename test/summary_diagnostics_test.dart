import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/summary_diagnostics.dart';

void main() {
  const enabled = bool.fromEnvironment('MOMENTAI_SUMMARY_DIAGNOSTICS');
  final previous = debugPrint;
  tearDown(() {
    debugPrint = previous;
    SummaryInvocation.observer = null;
  });

  test('the offline preflight is separate from requests and fully opt-in', () {
    final lines = <String>[];
    debugPrint = (String? s, {int? wrapWidth}) => lines.add(s!);
    var observed = false;
    SummaryInvocation.observer = (_, values) => observed = true;
    SummaryInvocation.checkConsole();
    expect(observed, isFalse);
    if (!enabled) {
      expect(lines, isEmpty);
      return;
    }
    const prefix = 'momentai.probe ';
    expect(lines, everyElement(startsWith(prefix)));
    final rows = lines
        .map((s) => jsonDecode(s.substring(prefix.length)) as Map)
        .toList();
    expect(rows.map((row) => row['phase']), [
      'request',
      'response',
      'visible',
      'generated',
      'saved',
    ]);
    expect(rows.map((row) => row['sequence']), everyElement(0));
    expect(rows.map((row) => row['startUtcMs']).toSet(), hasLength(1));
    expect(rows.last, containsPair('inputTokens', 1));
    expect(rows.last, containsPair('outputTokens', 2));
    expect(rows.last, containsPair('reasoningTokens', 0));
    expect(rows.last, containsPair('totalTokens', 3));
  });

  test(
    'private summary telemetry requires opt-in and only emits timing and usage',
    () {
      final lines = <String>[];
      debugPrint = (String? s, {int? wrapWidth}) => lines.add(s!);
      final before = DateTime.now().millisecondsSinceEpoch;
      const id = 'private-id';
      final trace = SummaryInvocation.start(id)
        ..response()
        ..response()
        ..usage(input: 900, output: 210, total: 1110, reasoning: 'sensitive');
      markSummaryVisible(id);
      trace.finished();
      trace.saved();
      if (!enabled) {
        expect(lines, isEmpty);
        return;
      }
      final phases = <String>[];
      for (final line in lines) {
        const prefix = 'momentai.summary ';
        expect(line, startsWith(prefix));
        final map = jsonDecode(line.substring(prefix.length)) as Map;
        phases.add(map.remove('phase') as String);
        expect(
          map['startUtcMs'],
          inInclusiveRange(before, DateTime.now().millisecondsSinceEpoch),
        );
        expect(
          map.keys,
          everyElement(
            isIn([
              'startUtcMs',
              'elapsedMs',
              'sequence',
              'inputTokens',
              'outputTokens',
              'totalTokens',
            ]),
          ),
        );
        expect(map.values, everyElement(isA<int>()));
      }
      expect(phases, ['request', 'response', 'visible', 'generated', 'saved']);
      expect(lines.last, contains('"totalTokens":1110'));
      expect(lines.last, isNot(contains('reasoningTokens')));
    },
  );

  test('diagnostic failure cannot break a summary or its save', () {
    debugPrint = (String? s, {int? wrapWidth}) => throw StateError('console');
    SummaryInvocation.observer = (_, values) => throw StateError('sink');
    SummaryInvocation.checkConsole();
    final trace = SummaryInvocation.start('test')..response();
    markSummaryVisible('test');
    trace
      ..finished()
      ..saveFailed()
      ..saved();
    SummaryInvocation.start('other').failed('other', cancelled: true);
  });
}
