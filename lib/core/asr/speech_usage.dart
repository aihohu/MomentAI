import 'dart:convert';
import 'dart:io';

enum SpeechAttemptStatus { running, complete, failed }

enum SpeechStage { connecting, starting, streaming, finishing }

enum SpeechFailureReason {
  cancelled,
  timeout,
  connection,
  socketClosed,
  socketError,
  send,
  invalidResponse,
  service,
  unexpectedFinish,
}

// Do not persist untrusted service codes, close reasons or exception strings.
enum SpeechFailureCode {
  http401,
  http403,
  invalidApiKey,
  accessDenied,
  invalidParameter,
  modelNotFound,
  arrearage,
  throttling,
  internalError,
}

class SpeechFailure {
  const SpeechFailure({
    required this.stage,
    required this.reason,
    required this.at,
    this.code,
  });

  final SpeechStage stage;
  final SpeechFailureReason reason;
  final DateTime at;
  final SpeechFailureCode? code;

  Map<String, Object?> toJson() => {
    'stage': stage.name,
    'reason': reason.name,
    'at': at.toUtc().toIso8601String(),
    'code': ?code?.name,
  };

  // A newer diagnostic schema must not invalidate the original usage fields.
  static SpeechFailure? tryParse(Object? data) {
    if (data is! Map) return null;
    final stage = SpeechStage.values.asNameMap()[data['stage']];
    final reason = SpeechFailureReason.values.asNameMap()[data['reason']];
    final time = data['at'];
    final at = time is String ? DateTime.tryParse(time) : null;
    if (stage == null || reason == null || at == null) return null;
    return SpeechFailure(
      stage: stage,
      reason: reason,
      at: at,
      code: SpeechFailureCode.values.asNameMap()[data['code']],
    );
  }
}

/// Per-task measurements only. File naming and fields deliberately omit the
/// endpoint, key, audio, transcript and model output.
class SpeechUsage {
  const SpeechUsage({
    required this.id,
    required this.startedAt,
    required this.sentSamples,
    required this.status,
    this.reportedSeconds,
    this.failure,
    this.retryIndex,
  });
  final String id;
  final DateTime startedAt;
  final int sentSamples;
  final int? reportedSeconds;
  final SpeechAttemptStatus status;
  final SpeechFailure? failure;
  // One-based count within the live recorder. Absent for first starts and
  // normal resumes from pause, including those in older recordings.
  final int? retryIndex;

  Map<String, Object?> toJson() => {
    'startedAt': startedAt.toUtc().toIso8601String(),
    'sentSamples': sentSamples,
    'reportedSeconds': ?reportedSeconds,
    'status': status.name,
    'failure': ?failure?.toJson(),
    'retryIndex': ?retryIndex,
  };
}

class SpeechUsageStore {
  // Session archives have an explicit set of entries. These device-local
  // receipts stay alongside the recording and disappear when it is deleted.
  static const _folder = 'speech_usage_v1';
  static final _taskId = RegExp(r'^[a-f0-9]{32}$');

  static Future<void> save(
    String directory,
    SpeechUsage attempt, {
    Future<void> Function(String path)? prepareDirectory,
  }) async {
    if (!_taskId.hasMatch(attempt.id)) throw const FormatException();
    final dir = Directory('$directory/$_folder');
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) await dir.create();
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException();
    }
    // Exclude this directory from iOS backups before any receipt or temporary file exists.
    await prepareDirectory?.call(dir.path);
    final file = File('${dir.path}/${attempt.id}.json');
    final part = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    await part.create(exclusive: true);
    try {
      await part.writeAsString(jsonEncode(attempt.toJson()), flush: true);
      await part.rename(file.path);
    } finally {
      if (await part.exists()) await part.delete();
    }
  }

  static Stream<SpeechUsage> read(String directory) async* {
    final dir = Directory('$directory/$_folder');
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.directory) throw const FormatException();
    yield* dir
        .list(followLinks: false)
        .where((file) => file.path.endsWith('.json'))
        .asyncMap(_readAttempt);
  }

  static Future<SpeechUsage> _readAttempt(FileSystemEntity file) async {
    final name = file.uri.pathSegments.last;
    final id = name.substring(0, name.length - 5);
    if (file is! File || !_taskId.hasMatch(id) || await file.length() > 4096) {
      throw const FormatException();
    }
    final fields = jsonDecode(await file.readAsString()) as Map;
    final sent = fields['sentSamples'] as int;
    final seconds = fields['reportedSeconds'] as int?;
    final retryIndex = fields['retryIndex'];
    if (sent < 0 || (seconds != null && seconds < 0)) {
      throw const FormatException();
    }
    return SpeechUsage(
      id: id,
      startedAt: DateTime.parse(fields['startedAt'] as String),
      sentSamples: sent,
      reportedSeconds: seconds,
      status: SpeechAttemptStatus.values.byName(fields['status'] as String),
      failure: SpeechFailure.tryParse(fields['failure']),
      retryIndex: retryIndex is int && retryIndex > 0 ? retryIndex : null,
    );
  }
}
