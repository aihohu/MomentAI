import 'dart:convert';
import 'dart:io';

enum SpeechAttemptStatus { running, complete, failed }

/// Per-task measurements only. File naming and fields deliberately omit the
/// endpoint, key, audio, transcript and model output.
class SpeechUsage {
  const SpeechUsage({
    required this.id,
    required this.startedAt,
    required this.sentSamples,
    required this.status,
    this.reportedSeconds,
  });
  final String id;
  final DateTime startedAt;
  final int sentSamples;
  final int? reportedSeconds;
  final SpeechAttemptStatus status;

  Map<String, Object?> toJson() => {
    'startedAt': startedAt.toUtc().toIso8601String(),
    'sentSamples': sentSamples,
    'reportedSeconds': ?reportedSeconds,
    'status': status.name,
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
    if (sent < 0 || (seconds != null && seconds < 0)) {
      throw const FormatException();
    }
    return SpeechUsage(
      id: id,
      startedAt: DateTime.parse(fields['startedAt'] as String),
      sentSamples: sent,
      reportedSeconds: seconds,
      status: SpeechAttemptStatus.values.byName(fields['status'] as String),
    );
  }
}
