import '../native_values.dart';

class SessionExportResult {
  const SessionExportResult({
    required this.sessionId,
    required this.exportId,
    required this.directory,
    required this.archivePath,
    required this.markdownPath,
    required this.jsonPath,
    required this.jsonlPath,
    required this.audioPath,
    required this.manifestPath,
    required this.audioSamples,
    required this.durationMs,
    required this.timelineItemCount,
    required this.transcriptCount,
    required this.imageCount,
    required this.payloadFileCount,
    required this.archiveByteCount,
    required this.archiveSha256,
    this.canonicalTextStatus = 'live',
    this.canonicalTextLayer = 'live',
    this.refinedTranscriptCount = 0,
    this.fallbackTranscriptCount = 0,
  });

  factory SessionExportResult.fromMap(Map<Object?, Object?> map) =>
      SessionExportResult(
        sessionId: map['sessionId']?.toString() ?? '',
        exportId: map['exportId']?.toString() ?? '',
        directory: map['directory']?.toString() ?? '',
        archivePath: map['archivePath']?.toString() ?? '',
        markdownPath: map['markdownPath']?.toString() ?? '',
        jsonPath: map['jsonPath']?.toString() ?? '',
        jsonlPath: map['jsonlPath']?.toString() ?? '',
        audioPath: map['audioPath']?.toString() ?? '',
        manifestPath: map['manifestPath']?.toString() ?? '',
        audioSamples: numberValue(map['audioSamples']),
        durationMs: numberValue(map['durationMs']),
        timelineItemCount: numberValue(map['timelineItemCount']),
        transcriptCount: numberValue(map['transcriptCount']),
        imageCount: numberValue(map['imageCount']),
        payloadFileCount: numberValue(map['payloadFileCount']),
        archiveByteCount: numberValue(map['archiveByteCount']),
        archiveSha256: map['archiveSha256']?.toString() ?? '',
        canonicalTextStatus: map['canonicalTextStatus']?.toString() ?? 'live',
        canonicalTextLayer: map['canonicalTextLayer']?.toString() ?? 'live',
        refinedTranscriptCount: numberValue(map['refinedTranscriptCount']),
        fallbackTranscriptCount: numberValue(map['fallbackTranscriptCount']),
      );

  final String sessionId;
  final String exportId;
  final String directory;
  final String archivePath;
  final String markdownPath;
  final String jsonPath;
  final String jsonlPath;
  final String audioPath;
  final String manifestPath;
  final int audioSamples;
  final int durationMs;
  final int timelineItemCount;
  final int transcriptCount;
  final int imageCount;
  final int payloadFileCount;
  final int archiveByteCount;
  final String archiveSha256;
  final String canonicalTextStatus;
  final String canonicalTextLayer;
  final int refinedTranscriptCount;
  final int fallbackTranscriptCount;
}
