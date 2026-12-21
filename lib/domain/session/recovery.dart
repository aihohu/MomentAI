import '../native_values.dart';

/// Older snapshots could report zero loss and pass without a progress receipt.
/// Only trust an explicit measurement. Damage can still be proven independently.
({bool known, bool pass, bool hasGap, int ms}) _recoveryEvidence(
  Map<Object?, Object?> map,
) {
  final raw = map['rpoMs'];
  final ms = raw is int && raw >= 0 ? raw : null;
  final known = map['rpoKnown'] == true && ms != null;
  final corrupt = numberValue(map['corruptChunks']) > 0;
  final committed = map['lastCommittedSample'];
  final observed = map['observedSamples'];
  final hasGap =
      map['rpoHasGap'] == true ||
      corrupt ||
      numberValue(map['discardedSamples']) > 0 ||
      (committed is int &&
          committed >= 0 &&
          observed is int &&
          observed > committed);
  return (
    known: known,
    pass: known && !corrupt && ms <= 2000 && map['rpoPass'] == true,
    hasGap: hasGap,
    ms: ms ?? 0,
  );
}

class RecoveryCandidate {
  const RecoveryCandidate({
    required this.sessionId,
    required this.directory,
    required this.state,
    required this.committedMs,
    required this.rpoMs,
    required this.rpoPass,
    this.rpoKnown = false,
    this.rpoHasGap = false,
    this.title = '',
    this.startedAt,
    this.observedMs = 0,
    this.imageCommittedCount = 0,
    this.imagePendingCount = 0,
  });

  factory RecoveryCandidate.fromMap(Map<Object?, Object?> map) {
    final samples = numberValue(map['lastCommittedSample']);
    final observedSamples = numberValue(map['observedSamples']);
    final evidence = _recoveryEvidence(map);
    return RecoveryCandidate(
      sessionId: map['sessionId']?.toString() ?? 'unknown',
      directory: map['directory']?.toString() ?? '',
      state: map['state']?.toString() ?? 'recovering',
      committedMs: (samples / 16).round(),
      rpoMs: evidence.ms,
      rpoPass: evidence.pass,
      rpoHasGap: evidence.hasGap,
      rpoKnown: evidence.known,
      title: map['title']?.toString() ?? '',
      startedAt: DateTime.tryParse(
        map['startedAtWall']?.toString() ?? '',
      )?.toLocal(),
      observedMs: (observedSamples / 16).round(),
      imageCommittedCount: numberValue(map['imageCommittedCount']),
      imagePendingCount: numberValue(map['imagePendingCount']),
    );
  }

  final String sessionId;
  final String directory;
  final String state;
  final int committedMs;
  final int rpoMs;
  final bool rpoPass;
  final bool rpoKnown;
  final bool rpoHasGap;
  final String title;
  final DateTime? startedAt;
  final int observedMs;
  final int imageCommittedCount;
  final int imagePendingCount;
}

class RecoveryOutcome {
  const RecoveryOutcome({
    required this.sessionId,
    required this.directory,
    required this.state,
    required this.committedMs,
    required this.observedMs,
    required this.rpoMs,
    required this.rpoPass,
    required this.quarantinedFiles,
    required this.corruptChunks,
    required this.discardedSamples,
    required this.imageCommittedCount,
    required this.imageFailedCount,
    required this.capturePendingCount,
    this.rpoKnown = false,
    this.rpoHasGap = false,
    this.rpoIsUpperBound = false,
  });

  factory RecoveryOutcome.fromMap(Map<Object?, Object?> map) {
    final committedSamples = numberValue(map['lastCommittedSample']);
    final observedSamples = numberValue(map['observedSamples']);
    final evidence = _recoveryEvidence(map);
    return RecoveryOutcome(
      sessionId: map['sessionId']?.toString() ?? '',
      directory: map['directory']?.toString() ?? '',
      state: map['state']?.toString() ?? 'completed',
      committedMs: (committedSamples / 16).round(),
      observedMs: (observedSamples / 16).round(),
      rpoMs: evidence.ms,
      rpoPass: evidence.pass,
      rpoHasGap: evidence.hasGap,
      quarantinedFiles: numberValue(map['quarantinedFiles']),
      corruptChunks: numberValue(map['corruptChunks']),
      discardedSamples: numberValue(map['discardedSamples']),
      imageCommittedCount: numberValue(map['imageCommittedCount']),
      imageFailedCount: numberValue(map['imageFailedCount']),
      capturePendingCount: numberValue(map['capturePendingCount']),
      rpoKnown: evidence.known,
      rpoIsUpperBound: evidence.known && map['rpoIsUpperBound'] == true,
    );
  }

  final String sessionId;
  final String directory;
  final String state;
  final int committedMs;
  final int observedMs;
  final int rpoMs;
  final bool rpoPass;
  final int quarantinedFiles;
  final int corruptChunks;
  final int discardedSamples;
  final int imageCommittedCount;
  final int imageFailedCount;
  final int capturePendingCount;
  final bool rpoKnown;
  final bool rpoHasGap;
  final bool rpoIsUpperBound;

  // Android has also used completed_with_gaps for an unmeasured stop.
  bool get hasConfirmedGaps =>
      rpoHasGap ||
      corruptChunks > 0 ||
      discardedSamples > 0 ||
      (rpoKnown && !rpoIsUpperBound && rpoMs > 0);
}
