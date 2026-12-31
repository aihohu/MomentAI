import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:momentai/l10n/app_localization.dart';

import 'ai_models.dart';

/// Keep the recorded order and wire format used by existing chat answers.
String aiSourceSetFingerprint(List<String> fingerprints) =>
    switch (fingerprints.length) {
      0 => 'conversation-only-v1',
      1 => fingerprints.single,
      _ => sha256.convert(utf8.encode(jsonEncode(fingerprints))).toString(),
    };

/// One version per ordered source list. Older messages used translated labels
/// from a single interface language across all recordings in a request.
class AiSourceVersions {
  AiSourceVersions(List<AiSourceSnapshot> sources)
    : sources = List.unmodifiable(sources),
      current = aiSourceSetFingerprint([
        for (final source in sources) source.fingerprint,
      ]);

  final List<AiSourceSnapshot> sources;
  final String current;

  bool matches(String version) => version == current || all.contains(version);

  late final Set<String> all = Set.unmodifiable({current, ..._legacy()});

  // Reuse already-loaded text to restore transient timing only for a
  // reference in the saved answer. Never add links to old conversations.
  Map<AiCitation, AiCitation> chatCues(Iterable<AiRun> runs) {
    if (!sources.any(
      (s) => s.segments.any((row) => row.wordStarts.isNotEmpty),
    )) {
      return const {};
    }
    final cues = <AiCitation, AiCitation>{};
    for (final run in runs) {
      if (run.kind != AiRunKind.chat ||
          run.status != AiRunStatus.complete ||
          run.citations.isEmpty) {
        continue;
      }
      final current = AiPreparedRequest._chatQuotes(sources, run.text).toList();
      for (final saved in run.citations) {
        // Respect answer order, just as when the passage was first saved.
        final match = current.where(saved.samePassage).firstOrNull;
        if (match != null && match.word != null) cues[saved] = match;
      }
    }
    return cues;
  }

  Iterable<String> _legacy() sync* {
    if (sources.isEmpty) return;
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = lookupAppLocalizations(locale);
      final versions = <String>[];
      for (final source in sources) {
        final version = source.legacyFingerprint(strings);
        if (version == null) break;
        versions.add(version);
      }
      if (versions.length == sources.length) {
        yield aiSourceSetFingerprint(versions);
      }
    }
  }
}

class AiMessage {
  const AiMessage(this.role, this.content);
  final String role;
  final String content;
  Map<String, String> toMap() => {'role': role, 'content': content};
}

/// Immutable request presented to the user before a single paid network call.
class AiPreparedRequest {
  AiPreparedRequest._({
    required this.configuration,
    required this.sourceVersions,
    required this.ownerRecordingId,
    required this.kind,
    required this.question,
    required this.messages,
    required this.historyCount,
    required this.omittedHistoryCount,
    this.conversationId,
    this.forkedFrom,
  });
  final AiConfiguration configuration;
  final String? ownerRecordingId;
  final AiSourceVersions sourceVersions;
  List<AiSourceSnapshot> get sources => sourceVersions.sources;
  AiSourceSnapshot? get source => sources.length == 1 ? sources.single : null;
  String get sourceFingerprint => sourceVersions.current;
  final AiRunKind kind;
  final String question;
  final List<AiMessage> messages;
  final int historyCount;
  final int omittedHistoryCount;
  final String? conversationId;
  // Create the new thread only when the first send is actually committed.
  final String? forkedFrom;

  // Provider timestamps, identifiers and links are never navigation targets.
  static final _quotedText = RegExp(
    r'「([^「」]{2,240})」|“([^“”]{2,240})”|"([^"]{2,240})"',
  );

  static Map<String, AiCitation> summaryQuotes(
    AiSourceSnapshot source,
    String answer,
  ) {
    if (source.segments.isEmpty) return const {};
    final result = <String, AiCitation>{};
    for (final match in _quotedText.allMatches(answer).take(64)) {
      final quote = (match[1] ?? match[2] ?? match[3]!).trim();
      if (quote.runes.length < 4) continue;
      final citation = source.quoteIndex.resolve(quote);
      if (citation != null) result[match[0]!] = citation;
    }
    return result;
  }

  List<AiCitation> resolveCitations(String answer) {
    if (sources.isEmpty || (kind == AiRunKind.summary && source == null)) {
      return const [];
    }
    final citations = kind == AiRunKind.summary
        ? summaryQuotes(sources.single, answer).values
        : _chatQuotes(sources, answer);
    final result = <(String, String, String), AiCitation>{};
    for (final c in citations) {
      result.putIfAbsent((c.sessionId, c.segmentId, c.textDigest), () => c);
    }
    return List.unmodifiable(result.values);
  }

  static Iterable<AiCitation> _chatQuotes(
    List<AiSourceSnapshot> sources,
    String answer,
  ) sync* {
    final checked = <String>{};
    for (final match in _quotedText.allMatches(answer).take(64)) {
      final quote = (match[1] ?? match[2] ?? match[3]!).trim();
      if (quote.length < 2 || !checked.add(quote)) continue;
      final input = sources
          .where((s) => s.containsSentQuote(quote))
          .take(2)
          .singleOrNull;
      final citation = input?.chatCitation(quote);
      if (citation != null) yield citation;
    }
  }

  int get characterCount =>
      messages.fold(0, (sum, item) => sum + item.content.length);
  String get preview => messages
      .where((item) => item.role != 'system')
      .map((item) => '${item.role}:\n${item.content}')
      .join('\n\n');

  /// Existing recording-specific summary and chat, including archived sessions.
  static AiPreparedRequest create({
    required AiConfiguration configuration,
    required AiSourceSnapshot source,
    required AiRunKind kind,
    required AiDocument document,
    String question = '',
    String? conversationId,
  }) {
    if (document.sessionId != source.sessionId) {
      throw AiFailure(l10n.thisRecordingHasNoUsableTextFor);
    }
    return _build(
      configuration,
      [source],
      kind,
      document,
      question,
      conversationId,
      ownerRecordingId: source.sessionId,
    );
  }

  /// Only explicit, exact scope matches are eligible. Never load source data here.
  static AiPreparedRequest chat({
    required AiConfiguration configuration,
    required AiConversation conversation,
    required List<AiSourceSnapshot> sources,
    required AiDocument document,
    required String question,
  }) {
    final byId = {for (final source in sources) source.sessionId: source};
    if (sources.length != byId.length ||
        sources.length != conversation.records.length ||
        !conversation.recordIds.every(byId.containsKey)) {
      throw AiFailure(l10n.chatScopeMismatch);
    }
    return _build(
      configuration,
      [for (final id in conversation.recordIds) byId[id]!],
      AiRunKind.chat,
      document,
      question,
      conversation.id,
    );
  }

  static String _summaryInstructions(AiSourceSnapshot source) {
    // Constrain the output format, never truncate the transcript or make
    // a second request. Duration alone says little about how much was said.
    return source.text.trim().runes.take(321).length <= 320
        ? l10n.summarizeShortRecording
        : l10n.organizeThisRecordingUseExactlyTheFollowing;
  }

  static AiPreparedRequest _build(
    AiConfiguration configuration,
    List<AiSourceSnapshot> sources,
    AiRunKind kind,
    AiDocument document,
    String question,
    String? conversationId, {
    String? ownerRecordingId,
  }) {
    if (sources.any((source) => source.text.trim().isEmpty)) {
      throw AiFailure(l10n.thisRecordingHasNoUsableTextFor);
    }
    if (document.runs.length >= 100) {
      throw AiFailure(l10n.aiHistoryHasReachedItsLimitDelete);
    }
    question = question.trim();
    if (kind == AiRunKind.chat &&
        (question.isEmpty || question.length > 4000)) {
      throw AiFailure(l10n.enterAQuestionOfNoMoreThan);
    }
    final chat = kind == AiRunKind.chat
        ? document.conversations
              .where((c) => c.id == conversationId)
              .firstOrNull
        : null;
    if (kind == AiRunKind.chat && chat == null) {
      throw AiFailure(l10n.thisConversationNoLongerExistsCreateOr);
    }
    final versions = AiSourceVersions(sources);
    final allHistory = document.runs
        .where(
          (run) =>
              run.kind == AiRunKind.chat &&
              run.conversationId == conversationId,
        )
        .toList();
    final canContinue = chat?.targets(configuration) ?? false;
    final switched = chat?.continuationTarget != null;
    final fork =
        chat != null &&
        !canContinue &&
        (allHistory.isNotEmpty || chat.sentTarget != null);
    if (fork && document.conversations.length >= aiMaximumConversations) {
      throw AiFailure(l10n.theConversationLimitHasBeenReachedDelete);
    }
    final recent = canContinue
        ? allHistory.reversed
              .where(
                (run) =>
                    run.status == AiRunStatus.complete &&
                    versions.matches(run.sourceFingerprint) &&
                    (switched || run.matchesChatRoute(configuration)),
              )
              .take(6)
              .toList()
              .reversed
        : const <AiRun>[];
    final messages = <AiMessage>[
      if (sources.isNotEmpty) ...[
        AiMessage(
          'system',
          kind == AiRunKind.summary
              ? l10n.summarySystem
              : sources.any((s) => s.segments.isNotEmpty)
              ? '${l10n.youAreARecordingAssistantAnswerOnly}\n${l10n.chatVerbatimCitationInstruction}'
              : l10n.youAreARecordingAssistantAnswerOnly,
        ),
        for (final source in sources)
          AiMessage(
            'user',
            l10n.theFollowingJsonContainsTheCompleteText(
              jsonEncode(source.payload),
            ),
          ),
      ],
      for (final run in recent) ...[
        AiMessage('user', run.question),
        AiMessage('assistant', run.text),
      ],
      AiMessage(
        'user',
        kind == AiRunKind.summary
            ? _summaryInstructions(sources.single)
            : question,
      ),
    ];
    return AiPreparedRequest._(
      configuration: configuration,
      sourceVersions: versions,
      ownerRecordingId: ownerRecordingId,
      kind: kind,
      question: kind == AiRunKind.chat ? question : '',
      messages: List.unmodifiable(messages),
      historyCount: recent.length,
      omittedHistoryCount: kind == AiRunKind.chat
          ? allHistory.length - recent.length
          : 0,
      conversationId: fork ? newAiId() : chat?.id,
      forkedFrom: fork ? chat.id : null,
    );
  }
}
