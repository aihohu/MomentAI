import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/session/session_transfer_gateway.dart';
import 'package:momentai/domain/session/session_summary.dart';

import 'sessions.dart';

class FakeTransferGateway implements SessionTransferGateway {
  FakeTransferGateway({this.repository});
  static const _previewId = 'preview-1';
  final FakeSessionRepository? repository;
  final formats = <SessionShareFormat>[];
  final sharedPlainText = <String>[];
  final sharedSessionIds = <String>[];
  @override
  Future<void> sharePlainText(
    String text, {
    List<String> sessionIds = const [],
  }) async {
    sharedPlainText.add(text);
    sharedSessionIds.addAll(sessionIds);
  }

  Completer<void>? shareGate;
  Completer<void>? readTextGate;
  Completer<void>? commitGate;
  String? lastSessionId;
  String? lastReadingText;
  Object? pickError;
  Object? readTextError;
  int readTextCount = 0;
  final shareText =
      '分享标题\n文字来源：SenseVoice 精修\n⚠️ 已确认缺口\n\n${List.filled(1000, '完整中文段落 🎙️\n').join()}\n随想\n保留最后一句。';
  int commitCount = 0;
  int cancelCount = 0;
  bool? asCopy;

  @override
  Future<void> shareSession(
    String sessionId,
    SessionShareFormat format, {
    String? readingText,
  }) async {
    lastReadingText = readingText;
    lastSessionId = sessionId;
    formats.add(format);
    await shareGate?.future;
  }

  @override
  Future<String> readSessionText(
    String sessionId, {
    String? readingText,
  }) async {
    lastReadingText = readingText;
    lastSessionId = sessionId;
    readTextCount++;
    await readTextGate?.future;
    if (readTextError != null) throw readTextError!;
    return shareText;
  }

  @override
  Future<SessionImportPreview?> pickImport() async {
    if (pickError != null) throw pickError!;
    return SessionImportPreview(
      token: _previewId,
      sessionId: 'session_2',
      title: '待导入记录',
      startedAt: DateTime(2026, 8, 31, 21),
      stoppedAt: DateTime(2026, 8, 31, 21, 2, 23),
      durationSamples: 228_853,
      archiveBytes: 800000,
      timelineItemCount: 6,
      hasConfirmedGaps: true,
      conflict: true,
    );
  }

  @override
  Future<SessionSummary> commitImport(
    String token, {
    required bool asCopy,
  }) async {
    expect(token, _previewId);
    commitCount++;
    this.asCopy = asCopy;
    await commitGate?.future;
    final session = sessionSummary(
      id: 'session_import_copy',
      title: '导入副本',
      startedAt: DateTime(2026, 8, 31, 21),
      durationMs: 143000,
    );
    repository?.items.add(session);
    return session;
  }

  @override
  Future<void> cancelImport() async {
    cancelCount++;
  }
}
