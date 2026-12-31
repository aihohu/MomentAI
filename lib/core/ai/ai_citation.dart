import 'dart:convert';

import 'package:crypto/crypto.dart';

/// The text comes from the same timeline projection that the reader displays.
/// This index stays on the device and is discarded when the request finishes.
class AiSourceSegment {
  const AiSourceSegment({
    required this.segmentId,
    required this.startSample,
    required this.text,
    this.endSample,
    this.mayJoinPrevious = false,
    this.wordStarts = const {},
  });

  final String segmentId;
  final int startSample;
  final String text;
  final int? endSample;
  // Set only after verifying the entire adjacent span against the timeline.
  final bool mayJoinPrevious;
  // Local UTF-16 offsets and absolute PCM samples. Neither leaves this device.
  final Map<int, int> wordStarts;

  bool follows(AiSourceSegment previous) {
    final end = previous.endSample;
    return mayJoinPrevious &&
        end != null &&
        end > previous.startSample &&
        endSample != null &&
        endSample! > startSample &&
        startSample >= end &&
        segmentId.isNotEmpty &&
        text.trim().isNotEmpty;
  }
}

/// No transcript copy is needed to check a saved reference after an edit.
class AiCitation {
  const AiCitation({
    required this.sessionId,
    required this.recordTitle,
    required this.segmentId,
    required this.startSample,
    required this.textDigest,
    this.word,
  });

  factory AiCitation.fromSegment(
    String sessionId,
    String recordTitle,
    AiSourceSegment segment,
  ) => AiCitation(
    sessionId: sessionId,
    recordTitle: recordTitle,
    segmentId: segment.segmentId,
    startSample: segment.startSample,
    textDigest: _digest(segment.text),
  );

  final String sessionId;
  final String recordTitle;
  final String segmentId;
  final int startSample;
  final String textDigest;

  // A precise cue is transient. The serialized reference remains anchored at
  // the original segment so a cold reopen can safely fall back to its start.
  final ({int offset, int sample})? word;
  int get playbackSample => word == null
      ? startSample
      : (word!.sample - 24000).clamp(startSample, word!.sample);

  bool samePassage(AiCitation other) =>
      sessionId == other.sessionId &&
      startSample == other.startSample &&
      segmentId == other.segmentId &&
      textDigest == other.textDigest;

  static const maxSegments = 8;

  static String _passageDigest(List<AiSourceSegment> parts) => parts.length == 1
      ? _digest(parts.single.text)
      : _digest(
          jsonEncode([
            'passage-v1',
            for (final s in parts)
              [s.segmentId, s.startSample, s.endSample, s.text],
          ]),
        );

  factory AiCitation.fromPassage(
    String sessionId,
    String title,
    List<AiSourceSegment> parts,
    int offset,
  ) {
    final first = parts.first;
    final sample = first.wordStarts[offset];
    return AiCitation(
      sessionId: sessionId,
      recordTitle: title,
      segmentId: first.segmentId,
      startSample: first.startSample,
      textDigest: _passageDigest(parts),
      word:
          sample != null &&
              sample >= first.startSample &&
              sample < (first.endSample ?? 0)
          ? (offset: offset, sample: sample)
          : null,
    );
  }

  // Recompute the original digest without storing quote text or a new field
  // in AI history. A change to any contributing row invalidates the link.
  bool matchesPassage(String id, List<AiSourceSegment> rows) =>
      resolvePassage(id, rows) != null;

  ({List<AiSourceSegment> parts, int sample})? resolvePassage(
    String id,
    List<AiSourceSegment> rows,
  ) {
    if (id != sessionId) return null;
    final i = rows.indexWhere((s) => s.segmentId == segmentId);
    if (i < 0 || rows[i].startSample != startSample) return null;
    final ids = <String>{};
    for (var j = i; j < rows.length && j < i + maxSegments; j++) {
      if (j > i && !rows[j].follows(rows[j - 1])) break;
      if (!ids.add(rows[j].segmentId)) return null;
      final parts = rows.sublist(i, j + 1);
      if (_passageDigest(parts) != textDigest) continue;
      if (rows.where((s) => ids.contains(s.segmentId)).length != parts.length) {
        return null;
      }
      // Evicting word hints or reopening must not invalidate verified text.
      final cue = word;
      final timed = cue != null && rows[i].wordStarts[cue.offset] == cue.sample;
      return (parts: parts, sample: timed ? playbackSample : startSample);
    }
    return null;
  }

  static String _digest(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  bool matchesSegment({
    required String segmentId,
    required int startSample,
    required String text,
  }) =>
      this.segmentId == segmentId &&
      this.startSample == startSample &&
      textDigest == _digest(text);

  static AiCitation? tryRead(Object? value) {
    if (value
        case {
          'sessionId': final String sessionId,
          'recordTitle': final String recordTitle,
          'segmentId': final String segmentId,
          'startSample': final int start,
          'textDigest': final String digest,
        }
        when sessionId.isNotEmpty &&
            segmentId.isNotEmpty &&
            start >= 0 &&
            RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      return AiCitation(
        sessionId: sessionId,
        recordTitle: recordTitle,
        segmentId: segmentId,
        startSample: start,
        textDigest: digest,
      );
    }
    return null;
  }

  Map<String, Object> toMap() => {
    'sessionId': sessionId,
    'recordTitle': recordTitle,
    'segmentId': segmentId,
    'startSample': startSample,
    'textDigest': textDigest,
  };
}
