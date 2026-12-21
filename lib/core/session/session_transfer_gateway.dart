import 'package:flutter/services.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../domain/session/session_summary.dart';

enum SessionShareFormat { text, markdown, audio, original }

class SessionImportPreview {
  const SessionImportPreview({
    required this.token,
    required this.sessionId,
    required this.title,
    required this.startedAt,
    required this.stoppedAt,
    required this.durationSamples,
    required this.archiveBytes,
    required this.timelineItemCount,
    required this.hasConfirmedGaps,
    required this.conflict,
  });

  factory SessionImportPreview.fromMap(Map<Object?, Object?> map) =>
      SessionImportPreview(
        token: map['token'] as String,
        sessionId: map['sessionId'] as String,
        title: map['title'] as String,
        startedAt: DateTime.parse(map['startedAtWall'] as String).toLocal(),
        stoppedAt: DateTime.parse(map['stoppedAtWall'] as String).toLocal(),
        durationSamples: (map['durationSamples'] as num).toInt(),
        archiveBytes: (map['archiveBytes'] as num).toInt(),
        timelineItemCount: (map['timelineItemCount'] as num).toInt(),
        hasConfirmedGaps: map['hasConfirmedGaps'] == true,
        conflict: map['conflict'] == true,
      );

  final String token;
  final String sessionId;
  final String title;
  final DateTime startedAt;
  final DateTime stoppedAt;
  final int durationSamples;
  final int archiveBytes;
  final int timelineItemCount;
  final bool hasConfirmedGaps;
  final bool conflict;
}

abstract interface class SessionTransferGateway {
  Future<void> sharePlainText(
    String text, {
    List<String> sessionIds = const [],
  });
  Future<void> shareSession(
    String sessionId,
    SessionShareFormat format, {
    String? readingText,
  });
  Future<String> readSessionText(String sessionId, {String? readingText});
  Future<SessionImportPreview?> pickImport();
  Future<SessionSummary> commitImport(String token, {required bool asCopy});
  Future<void> cancelImport();
}

class NativeSessionTransferGateway implements SessionTransferGateway {
  const NativeSessionTransferGateway();
  static const _channel = MethodChannel('org.hohu.momentai.product/transfer');

  @override
  Future<void> sharePlainText(
    String text, {
    List<String> sessionIds = const [],
  }) => _channel.invokeMethod<void>('sharePlainText', {
    'text': text,
    if (sessionIds.isNotEmpty) 'sessionIds': sessionIds,
  });

  @override
  Future<void> shareSession(
    String sessionId,
    SessionShareFormat format, {
    String? readingText,
  }) => _channel.invokeMethod<void>('shareSession', {
    'sessionId': sessionId,
    'format': format.name,
    'readingText': ?readingText,
  });

  @override
  Future<String> readSessionText(
    String sessionId, {
    String? readingText,
  }) async {
    final text = await _channel.invokeMethod<String>('readSessionText', {
      'sessionId': sessionId,
      'readingText': ?readingText,
    });
    if (text == null) throw StateError('Missing transcript result.');
    return text;
  }

  @override
  Future<SessionImportPreview?> pickImport() async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>('pickImport');
    return raw == null ? null : SessionImportPreview.fromMap(raw);
  }

  @override
  Future<SessionSummary> commitImport(
    String token, {
    required bool asCopy,
  }) async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>(
      'commitImport',
      {'token': token, 'asCopy': asCopy},
    );
    if (raw == null) throw StateError('Missing imported recording.');
    return SessionSummary.fromMap(raw);
  }

  @override
  Future<void> cancelImport() => _channel.invokeMethod<void>('cancelImport');
}

// Keep the operation, never the platform message. It can contain a path,
// exception text, or a message in a different language from the current UI.
enum SessionTransferFailure {
  busy,
  recording,
  cancelled,
  space,
  invalid,
  unsupported,
  tooLarge,
  audioBoundary,
  expired,
  conflict,
  unavailable,
  importFile,
  exportFile,
  share,
  readText,
  copyText;

  static SessionTransferFailure from(
    Object error,
    SessionTransferFailure operation,
  ) {
    if (error is! PlatformException) return operation;
    return switch (error.code) {
      'transfer_busy' => busy,
      'recording_active' => recording,
      'transfer_cancelled' || 'transfer_closed' => cancelled,
      'transfer_space' => space,
      'transfer_unavailable' => unavailable,
      'transfer_too_large' => tooLarge,
      'transfer_audio_boundary'
          when operation == exportFile || operation == share =>
        audioBoundary,
      'transfer_invalid' when operation == importFile => invalid,
      'transfer_unsupported' when operation == importFile => unsupported,
      'transfer_expired' when operation == importFile => expired,
      'transfer_conflict' when operation == importFile => conflict,
      _ => operation,
    };
  }

  String get message => switch (this) {
    busy => l10n.transferBusy,
    recording => l10n.transferRecordingActive,
    cancelled => l10n.transferCancelled,
    space => l10n.audioImportNoSpace,
    invalid => l10n.transferInvalidArchive,
    unsupported => l10n.transferUnsupportedArchive,
    tooLarge => l10n.transferArchiveTooLarge,
    audioBoundary => l10n.transferAudioBoundary,
    expired => l10n.audioImportExpired,
    conflict => l10n.transferConflict,
    unavailable => l10n.transferUnavailable,
    importFile => l10n.transferImportFailed,
    exportFile => l10n.transferExportFailed,
    share => l10n.homeShareFailed,
    readText => l10n.transferReadFailed,
    copyText => l10n.transferCopyFailed,
  };
}
