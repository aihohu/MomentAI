import 'dart:convert';

import 'package:crypto/crypto.dart';

/// The text comes from the same timeline projection that the reader displays.
/// This index stays on the device and is discarded when the request finishes.
class AiSourceSegment {
  const AiSourceSegment({
    required this.segmentId,
    required this.startSample,
    required this.text,
  });

  final String segmentId;
  final int startSample;
  final String text;
}

/// No transcript copy is needed to check a saved reference after an edit.
class AiCitation {
  const AiCitation({
    required this.sessionId,
    required this.recordTitle,
    required this.segmentId,
    required this.startSample,
    required this.textDigest,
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
