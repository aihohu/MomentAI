import 'package:flutter/foundation.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../core/session/session_experience_gateway.dart';
import '../domain/session/session_summary.dart';
import '../domain/timeline/timeline_item.dart';
import '../domain/timeline/transcription_gap.dart';
import '../domain/transcript/refined_full_text.dart';
import 'reading_text.dart';
import 'timeline_display_item.dart';

class SearchTextRange {
  const SearchTextRange(this.start, this.end);

  final int start;
  final int end;
}

List<SearchTextRange> searchTextRanges(String text, String query) {
  final value = query.trim();
  if (value.isEmpty) return const [];
  // RegExp offsets refer to the original UTF-16 string, even when Unicode
  // case folding changes a character's lowercase representation.
  return RegExp(RegExp.escape(value), caseSensitive: false, unicode: true)
      .allMatches(text)
      .map((match) => SearchTextRange(match.start, match.end))
      .toList(growable: false);
}

abstract class RecordSearchHit {
  const RecordSearchHit();

  String get text;
  SearchTextRange get range;
  TimelineItem? get playbackItem;
  String get sourceLabel;
  String get identity;

  String get preview {
    final untimed = playbackItem == null;
    var start = (range.start - (untimed ? 8 : 24)).clamp(0, text.length);
    var end = (range.end + 48).clamp(0, text.length);
    if (untimed) {
      // Keep early lines in a narrow preview focused on the matching paragraph.
      final lead = text.substring(start, range.start);
      start += lead.lastIndexOf('\n') + 1;
      final newline = text.substring(range.end, end).indexOf('\n');
      if (newline >= 0) end = range.end + newline;
    }
    if (start > 0 && _isLowSurrogate(text.codeUnitAt(start))) start -= 1;
    if (end < text.length && _isLowSurrogate(text.codeUnitAt(end))) end += 1;
    final before = start > 0 && text.codeUnitAt(start - 1) != 10;
    final after = end < text.length && text.codeUnitAt(end) != 10;
    return '${before ? '…' : ''}${text.substring(start, end)}${after ? '…' : ''}';
  }
}

class FullTextSearchHit extends RecordSearchHit {
  const FullTextSearchHit({
    required this.text,
    required this.range,
    required this.sourceLabel,
    this.playbackItem,
  });

  @override
  final String text;
  @override
  final SearchTextRange range;
  @override
  final TimelineItem? playbackItem;
  @override
  final String sourceLabel;
  @override
  String get identity => 'fullText:${range.start}';
}

class TimelineSearchHit extends RecordSearchHit {
  const TimelineSearchHit({
    required this.item,
    required this.text,
    required this.range,
    required this.textLayer,
  });

  final TimelineItem item;
  @override
  final String text;
  @override
  final SearchTextRange range;
  final TimelineTextLayer textLayer;

  @override
  TimelineItem get playbackItem => item;

  @override
  String get identity => '${item.playbackId}:${range.start}';

  @override
  String get sourceLabel => item.isThought
      ? l10n.note
      : item.type == gapTranscriptType
      ? l10n.gapTranscriptSource
      : switch (textLayer) {
          TimelineTextLayer.refined => l10n.refinedText,
          TimelineTextLayer.live ||
          TimelineTextLayer.fallback => l10n.originalTranscript,
        };
}

bool _isLowSurrogate(int code) => code >= 0xdc00 && code <= 0xdfff;

Iterable<TimelineSearchHit> searchTimeline(
  TimelineDisplayProjection projection,
  String query,
) sync* {
  for (final display in projection.items) {
    final item = display.source;
    if (!item.isTranscript && !(item.isThought && item.isCommitted)) continue;
    final text = item.isThought && display.displayText.isEmpty
        ? item.payload['text']?.toString() ?? ''
        : display.displayText;
    for (final range in searchTextRanges(text, query)) {
      yield TimelineSearchHit(
        item: item,
        text: text,
        range: range,
        textLayer: display.textLayer,
      );
    }
  }
}

class SearchNavigationTarget {
  const SearchNavigationTarget({
    required this.query,
    required this.playbackId,
    required this.matchStart,
    this.onRevalidated,
  });

  final String query;

  /// Null for a match in a continuous transcript with no verified audio anchor.
  final String? playbackId;
  final int matchStart;
  final ValueChanged<RecordSearchHit?>? onRevalidated;
}

class SessionSearchResult {
  const SessionSearchResult({
    required this.session,
    required this.titleMatches,
    required this.contentMatchCount,
    required this.previewHits,
  });

  final SessionSummary session;
  final List<SearchTextRange> titleMatches;
  final int contentMatchCount;
  final List<RecordSearchHit> previewHits;
}

/// A cancellable, text-only snapshot scan. No persistent index, audio reads,
/// model execution, or writes to the Session fact store are needed.
class RecordsSearchController extends ChangeNotifier {
  RecordsSearchController(this.gateway);

  final SessionExperienceGateway gateway;
  List<SessionSearchResult> results = const [];
  int scannedCount = 0;
  int totalCount = 0;
  int failedCount = 0;
  bool searching = false;
  int _generation = 0;
  bool _disposed = false;
  String _query = '';
  // Only one query's counts and at most three hits per recording are retained.
  // Include non-matches so an unchanged refresh never rescans the library.
  final _cache = <String, ({SessionSearchResult result, int revision})>{};
  bool canRefresh(String query) =>
      query.trim().isNotEmpty && _query == query.trim();

  // Detail reads the current text independently. A stale anchor can also
  // appear in imported copies of the same source, even when counts match.
  void invalidateHit(RecordSearchHit stale) {
    _cache.removeWhere(
      (_, entry) => entry.result.previewHits.any(
        (hit) => hit.identity == stale.identity && hit.text == stale.text,
      ),
    );
  }

  bool _sameSource(SessionSummary a, SessionSummary b) =>
      a.directory == b.directory &&
      a.startedAt == b.startedAt &&
      a.status == b.status &&
      a.durationSamples == b.durationSamples &&
      a.transcriptCount == b.transcriptCount &&
      a.thoughtCount == b.thoughtCount &&
      a.hasTranscriptionGaps == b.hasTranscriptionGaps &&
      a.recoveryCount == b.recoveryCount;

  void cancel() {
    _generation += 1;
    searching = false;
  }

  Future<void> search(
    String query,
    List<SessionSummary> sessions, {
    bool refresh = false,
    bool forceRead = false,
  }) async {
    final generation = ++_generation;
    final retaining = refresh && canRefresh(query);
    _query = query.trim();
    if (!retaining) {
      results = const [];
      _cache.clear();
    } else {
      final current = sessions.map((s) => s.sessionId).toSet();
      _cache.removeWhere((id, _) => !current.contains(id));
      // Deleted records must not be openable while other rows are being read.
      results = List.unmodifiable(
        results.where((r) => current.contains(r.session.sessionId)),
      );
    }
    scannedCount = 0;
    totalCount = sessions.length;
    failedCount = 0;
    searching = _query.isNotEmpty;
    if (!retaining) notifyListeners();
    if (!searching) return;
    final found = <SessionSearchResult>[];
    final revisions = gateway is SessionTextRevisions
        ? gateway as SessionTextRevisions
        : null;
    for (final session in List<SessionSummary>.of(sessions)) {
      if (_disposed || generation != _generation) return;
      final id = session.sessionId;
      final revision = revisions?.textRevision(id) ?? 0;
      final cached = _cache[id];
      final titleMatches = searchTextRanges(session.title, query);
      var contentMatchCount = 0;
      var readFailed = false;
      final previewHits = <RecordSearchHit>[];
      if (!forceRead &&
          cached != null &&
          cached.revision == revision &&
          _sameSource(cached.result.session, session)) {
        contentMatchCount = cached.result.contentMatchCount;
        previewHits.addAll(cached.result.previewHits);
      } else {
        try {
          final timeline = await gateway.timeline(session.directory);
          if (_disposed || generation != _generation) return;
          var refinement = const FullTextRefinementSnapshot.unavailable();
          try {
            refinement = await gateway.fullTextRefinement(session.directory);
          } catch (_) {
            readFailed = true;
          }
          if (_disposed || generation != _generation) return;
          final projection = projectTimelineForDisplay(
            timeline: timeline,
            refinement: refinement,
            preference: TimelineTextPreference.refined,
            includePostSegments: true,
          );
          for (final hit in _recordingHits(
            session,
            projection,
            refinement,
            query,
          )) {
            contentMatchCount += 1;
            if (previewHits.length < 3) previewHits.add(hit);
          }
        } catch (_) {
          if (_disposed || generation != _generation) return;
          readFailed = true;
        }
      }
      final result = SessionSearchResult(
        session: session,
        titleMatches: titleMatches,
        contentMatchCount: contentMatchCount,
        previewHits: previewHits,
      );
      if (readFailed) {
        failedCount += 1;
        _cache.remove(id);
      } else {
        _cache[id] = (result: result, revision: revision);
      }
      if (titleMatches.isNotEmpty || contentMatchCount > 0) found.add(result);
      scannedCount += 1;
      if (!retaining) {
        results = List.unmodifiable(found);
        notifyListeners();
      }
    }
    if (_disposed || generation != _generation) return;
    results = List.unmodifiable(found);
    searching = false;
    notifyListeners();
  }

  Iterable<RecordSearchHit> _recordingHits(
    SessionSummary session,
    TimelineDisplayProjection projection,
    FullTextRefinementSnapshot refinement,
    String query,
  ) sync* {
    final document = refinement.document;
    if (document != null &&
        (document.sessionId.isEmpty ||
            document.sessionId == session.sessionId) &&
        document.fullText.trim().isNotEmpty &&
        !projection.items.any(
          (row) => row.source.isTranscript && row.displayText.trim().isNotEmpty,
        )) {
      // Legacy imports can retain the entire transcript without any timed rows.
      // Use the same reading breaks as the detail page. Untimed annotations
      // follow the transcript, so its offsets stay unchanged.
      final text = formatReadingText(document.fullText).text;
      for (final range in searchTextRanges(text, query)) {
        yield FullTextSearchHit(
          text: text,
          range: range,
          sourceLabel: l10n.fullText,
        );
      }
    }
    yield* searchTimeline(projection, query);
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    super.dispose();
  }
}
