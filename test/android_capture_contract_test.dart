import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/poc/poc_bridge.dart';

void main() {
  test('recovery retains an upper bound separately from exact loss', () {
    final measured = RecoveryOutcome.fromMap({
      'state': 'completed_with_gaps',
      'rpoMs': 363,
      'rpoKnown': true,
      'rpoIsUpperBound': true,
      'rpoPass': true,
    });
    expect(measured.rpoIsUpperBound, isTrue);
    expect(measured.rpoKnown, isTrue);
    expect(measured.rpoMs, 363);
    expect(RecoveryOutcome.fromMap({'rpoKnown': false}).rpoKnown, isFalse);
  });
  test('manual interruption recovery is enabled only by native capability', () {
    final ios = PoCSnapshot.fromMap({'state': 'interrupted'});
    final android = PoCSnapshot.fromMap({
      'state': 'interrupted',
      'canResumeAfterInterruption': true,
    });
    expect(ios.canResume, isFalse);
    expect(android.canResume, isTrue);
    expect(android.canPause, isFalse);
    expect(android.canStop, isTrue);
    expect(PoCSnapshot.fromMap({'state': 'paused'}).canResume, isTrue);
  });

  test('missing receipt remains unknown instead of implying zero loss', () {
    final candidate = RecoveryCandidate.fromMap({
      'state': 'recording',
      'lastCommittedSample': 16000,
      'observedSamples': 16000,
      'rpoMs': 0,
      'rpoKnown': false,
      'rpoPass': false,
    });
    expect(candidate.committedMs, 1000);
    expect(candidate.rpoKnown, isFalse);
    expect(candidate.rpoPass, isFalse);
    expect(RecoveryCandidate.fromMap({'rpoMs': 500}).rpoKnown, isFalse);
  });

  test('a legacy success or malformed measurement cannot certify recovery', () {
    for (final map in <Map<String, Object?>>[
      {'rpoMs': 0},
      {'rpoKnown': 'true', 'rpoMs': 0},
      {'rpoKnown': true},
      {'rpoKnown': true, 'rpoMs': -1},
      {'rpoKnown': true, 'rpoMs': 'invalid'},
    ]) {
      map.addAll({
        'rpoPass': true,
        'rpoIsUpperBound': true,
        'state': 'completed_with_gaps',
      });
      final candidate = RecoveryCandidate.fromMap(map);
      final outcome = RecoveryOutcome.fromMap(map);
      expect(candidate.rpoKnown, isFalse);
      expect(candidate.rpoPass, isFalse);
      expect(outcome.rpoKnown, isFalse);
      expect(outcome.rpoIsUpperBound, isFalse);
      expect(outcome.rpoPass, isFalse);
      expect(outcome.hasConfirmedGaps, isFalse);
    }
  });

  test('confirmed damage survives unknown duration and older reports', () {
    for (final evidence in [
      {'rpoHasGap': true},
      {'corruptChunks': 1},
      {'discardedSamples': 1},
      {'lastCommittedSample': 16000, 'observedSamples': 16001},
    ]) {
      final candidate = RecoveryCandidate.fromMap(evidence);
      final outcome = RecoveryOutcome.fromMap(evidence);
      expect(candidate.rpoHasGap, isTrue);
      expect(outcome.hasConfirmedGaps, isTrue);
      expect(outcome.rpoKnown, isFalse);
      expect(outcome.rpoPass, isFalse);
    }
  });

  test('the upper bound alone cannot confirm a gap', () {
    for (final ms in [0, 300, 2000, 2001]) {
      final map = {
        'rpoKnown': true,
        'rpoMs': ms,
        'rpoIsUpperBound': true,
        'rpoPass': true,
      };
      final outcome = RecoveryOutcome.fromMap(map);
      expect(outcome.hasConfirmedGaps, isFalse);
      expect(outcome.rpoPass, ms <= 2000);
      expect(RecoveryCandidate.fromMap(map).rpoPass, ms <= 2000);
      expect(
        RecoveryOutcome.fromMap({...map, 'corruptChunks': 1}).rpoPass,
        isFalse,
      );
    }
  });
}
