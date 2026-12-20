import 'dart:async';

import 'package:momentai/core/session/session_repository.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';

class FakeSessionRepository implements SessionRepository {
  FakeSessionRepository({
    List<SessionSummary>? initialItems,
    this.failRename = false,
    this.failDelete = false,
    this.getSessionGate,
    this.activeSessionStatus = SessionStatus.completed,
    this.activeSessionTranscriptCount = 2,
    this.getSessionFailuresRemaining = 0,
  }) : items =
           initialItems ??
           [
             sessionSummary(
               id: 'session_2',
               title: '现场访谈',
               startedAt: DateTime(2026, 8, 17, 15),
               durationMs: 65000,
               imageCount: 2,
             ),
             sessionSummary(
               id: 'session_1',
               title: '课程笔记',
               startedAt: DateTime(2026, 8, 16, 9),
               durationMs: 125000,
               bookmarkCount: 3,
             ),
           ];

  var listCount = 0;
  final List<SessionSummary> items;
  final bool failRename;
  final bool failDelete;
  final Completer<void>? getSessionGate;
  final SessionStatus activeSessionStatus;
  final int activeSessionTranscriptCount;
  int getSessionFailuresRemaining;
  var renameCount = 0;
  var deleteCount = 0;
  var getSessionCount = 0;

  @override
  Future<void> deleteSession(String sessionId) async {
    deleteCount += 1;
    if (failDelete) throw StateError('delete failed');
    items.removeWhere((session) => session.sessionId == sessionId);
  }

  @override
  Future<SessionSummary> getSession(String sessionId) async {
    getSessionCount += 1;
    await getSessionGate?.future;
    if (getSessionFailuresRemaining > 0) {
      getSessionFailuresRemaining -= 1;
      throw StateError('transient detail read failure');
    }
    if (sessionId == 'session_active' &&
        !items.any((s) => s.sessionId == sessionId)) {
      return sessionSummary(
        id: sessionId,
        title: '产品化录音',
        startedAt: DateTime(2026, 8, 17, 16),
        durationMs: 2000,
        status: activeSessionStatus,
        transcriptCount: activeSessionTranscriptCount,
      );
    }
    return items.singleWhere((session) => session.sessionId == sessionId);
  }

  @override
  Future<List<SessionSummary>> listSessions() async {
    listCount += 1;
    return List.unmodifiable(items);
  }

  @override
  Future<SessionSummary> renameSession(String sessionId, String title) async {
    renameCount += 1;
    if (failRename) throw StateError('rename failed');
    final index = items.indexWhere((item) => item.sessionId == sessionId);
    final current = items[index];
    final renamed = copySummary(current, title: title.trim());
    items[index] = renamed;
    return renamed;
  }

  @override
  Future<StorageOverview> storageOverview() async => const StorageOverview(
    appUsedBytes: 24 * 1024 * 1024,
    availableBytes: 12 * 1024 * 1024 * 1024,
    totalBytes: 128 * 1024 * 1024 * 1024,
    minimumRequiredBytes: 512 * 1024 * 1024,
    canStartRecording: true,
    sessionCount: 2,
  );

  @override
  Stream<List<SessionSummary>> watchSessions() => const Stream.empty();
}

List<TimelineItem> interviewTimeline() {
  const paragraphs = [
    (0, '我们先从第一次录音说起。那天访谈已经开始，桌上还摊着一张写满批注的流程图。我希望打开手机就能继续听，不必在几个入口之间犹豫。'),
    (
      18,
      '走到第二步时，大家对模型名称的理解有些不同。有人记得服务商，有人只记得自己给它起的名字。我们拍下白板，准备回听这段话时再对照当时的草图。',
    ),
    (32, '这里值得停一下。如果录到一半遇到网络中断，最关心的还是声音有没有留下来。界面上要能看到正在保存，文字缺了哪一段也要找得回来。'),
    (108, '先确认配置流程，再讨论页面细节。下一轮我们再请一位第一次用的人，从开始录音走到回听，把需要解释的地方标出来。'),
  ];
  final rows = [
    for (final (time, text) in paragraphs)
      TimelineItem.fromMap({
        'kind': 'transcript',
        'segmentId': 'speech_$time',
        'sampleOffset': time * 16000,
        'endSample': (time + 10) * 16000,
        'startMs': time * 1000,
        'endMs': (time + 10) * 1000,
        'text': text,
      }),
    TimelineItem.fromMap({
      'kind': 'captureEvent',
      'eventId': 'note_12',
      'type': 'thought',
      'captureState': 'committed',
      'sampleOffset': 192000,
      'atMs': 12000,
      'text': '优先验证首次配置体验',
      'payload': {'text': '优先验证首次配置体验'},
    }),
  ];
  return rows..sort((a, b) => a.sampleOffset.compareTo(b.sampleOffset));
}

SessionSummary copySummary(SessionSummary source, {required String title}) =>
    SessionSummary(
      sessionId: source.sessionId,
      directory: source.directory,
      title: title,
      status: source.status,
      startedAt: source.startedAt,
      stoppedAt: source.stoppedAt,
      durationSamples: source.durationSamples,
      durationMs: source.durationMs,
      chunkCount: source.chunkCount,
      transcriptCount: source.transcriptCount,
      imageCount: source.imageCount,
      thoughtCount: source.thoughtCount,
      bookmarkCount: source.bookmarkCount,
      recoveryCount: source.recoveryCount,
      hasConfirmedGaps: source.hasConfirmedGaps,
      exportAvailable: source.exportAvailable,
    );

SessionSummary sessionSummary({
  required String id,
  required String title,
  required DateTime startedAt,
  required int durationMs,
  int imageCount = 0,
  int transcriptCount = 2,
  int bookmarkCount = 0,
  int thoughtCount = 0,
  bool hasTranscriptionGaps = false,
  String originalAudioName = '',
  SessionStatus status = SessionStatus.completed,
}) => SessionSummary(
  sessionId: id,
  directory: '/tmp/$id',
  title: title,
  isAudioImport: originalAudioName.isNotEmpty,
  originalAudioName: originalAudioName,
  status: status,
  startedAt: startedAt,
  stoppedAt: startedAt.add(Duration(milliseconds: durationMs)),
  durationSamples: durationMs * 16,
  durationMs: durationMs,
  chunkCount: durationMs ~/ 1000,
  transcriptCount: transcriptCount,
  imageCount: imageCount,
  thoughtCount: thoughtCount,
  hasTranscriptionGaps: hasTranscriptionGaps,
  bookmarkCount: bookmarkCount,
  recoveryCount: 0,
  hasConfirmedGaps: status == SessionStatus.completedWithGaps,
  exportAvailable: true,
);

TimelineItem captureTranscript(int index) => TimelineItem.fromMap({
  'kind': 'transcript',
  'segmentId': 'capture_transcript_$index',
  'sampleOffset': index * 32000,
  'endSample': (index + 1) * 32000,
  'startMs': index * 2000,
  'endMs': (index + 1) * 2000,
  'text': '这是录音中的第 ${index + 1} 段实时转写内容。',
});
