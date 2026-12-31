import '../core/ai/ai_models.dart';
import '../l10n/app_localization.dart';

class RecordingSummaryText {
  const RecordingSummaryText({
    required this.headline,
    required this.rawHeadline,
    required this.suggestedTitle,
    required this.overview,
    required this.keyPoints,
    required this.conclusions,
    this.tasks = '',
    this.openQuestions = '',
    this.additionalSections = const [],
  });

  final String suggestedTitle;
  final String headline;
  // Match quotations before collapsing display whitespace or unwrapping Markdown.
  final String rawHeadline;
  final String overview;
  final String keyPoints;
  final String conclusions;
  final String tasks;
  final String openQuestions;
  // Only display these. Never infer title or preview metadata from a new heading.
  final List<({String heading, String body})> additionalSections;

  int get keyPointCount => _itemCount(keyPoints);
  int get conclusionCount => _itemCount(conclusions);

  static final _known = {
    for (final locale in AppLocalizations.supportedLocales)
      for (final (index, name) in _headings(
        lookupAppLocalizations(locale),
      ).indexed)
        name: index,
  };
  static final _heading = RegExp(r'^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$');
  static bool isTitleHeading(String heading) => _known[heading] == 0;
  static bool isKnownHeading(String heading) => _known.containsKey(heading);

  static RecordingSummaryText? tryParse(
    String markdown, {
    bool preview = false,
  }) {
    final sections = <int, List<String>>{};
    final additional = <String, List<String>>{};
    int? current;
    List<String>? body;
    final lines = markdown.split('\n');
    for (final (index, line) in lines.indexed) {
      final match = _heading.firstMatch(line);
      if (match != null) {
        final name = match.group(1)!.trim();
        current = _known[name];
        if (current == null) {
          // A model may add its own sections after the summary metadata.
          // Keep ambiguous documents in the original Markdown layout.
          if (preview && index == lines.length - 1) break;
          if (!sections.containsKey(0) ||
              !sections.containsKey(1) ||
              additional.containsKey(name)) {
            return null;
          }
          body = additional[name] = [];
        } else {
          if (sections.containsKey(current)) return null;
          body = sections[current] = [];
        }
      } else if (body != null) {
        if (preview &&
            index == lines.length - 1 &&
            RegExp(r'^\s*#{1,6}\s*$').hasMatch(line)) {
          break;
        }
        body.add(line);
      } else if (line.trim().isNotEmpty) {
        return null;
      }
    }
    String read(int field) => sections[field]?.join('\n').trim() ?? '';
    final extraSections = [
      for (final entry in additional.entries)
        (heading: entry.key, body: entry.value.join('\n').trim()),
    ];
    if (!preview && extraSections.any((section) => section.body.isEmpty)) {
      return null;
    }
    final rawTitle = read(0);
    if (rawTitle.contains('\n') || rawTitle.runes.length > 100) return null;
    final title = _plainSummaryText(rawTitle);
    final rawHeadline = read(1);
    final headline = _plainSummaryText(rawHeadline);
    final overview = read(2), keyPoints = read(3), conclusions = read(4);
    final legacy =
        overview.isNotEmpty && keyPoints.isNotEmpty && conclusions.isNotEmpty;
    if (headline.isEmpty ||
        (!preview && title.isEmpty && (!legacy || sections.containsKey(0)))) {
      return null;
    }
    // Validate the original response first, even for older four-part results.
    // Remove only a whole, unambiguous placeholder from the display projection.
    String field(int index, String value) {
      if (value.isEmpty || value.length > 96) return value;
      final phrase = _plainSummaryText(
        value,
      ).replaceFirst(_period, '').toLowerCase();
      if (_emptyFields.contains(phrase)) return '';
      if (preview &&
          current == index &&
          _emptyFields.any((entry) => entry.startsWith(phrase))) {
        return '';
      }
      return value;
    }

    final intro = field(2, overview);
    final plainIntro = _plainSummaryText(intro).replaceFirst(_period, '');
    final repeated =
        plainIntro == title || plainIntro == headline.replaceFirst(_period, '');
    return RecordingSummaryText(
      suggestedTitle: title,
      headline: headline,
      rawHeadline: rawHeadline,
      overview: repeated ? '' : intro,
      keyPoints: field(3, keyPoints),
      conclusions: field(4, conclusions),
      tasks: field(5, read(5)),
      openQuestions: field(6, read(6)),
      additionalSections: extraSections,
    );
  }

  String get preview {
    final intro = _plainSummaryText(overview);
    final value = intro.isEmpty || _technical.hasMatch(intro)
        ? headline
        : intro;
    if (_technical.hasMatch(value)) return '';
    // A separate supporting quotation belongs in the detail view. Keep
    // inline quotations and qualifications inside the sentence intact.
    final line = value.replaceFirst(
      RegExp(r'(?<=[。！？.!?])\s*(?:「[^「」]*」|“[^“”]*”|"[^"]*")[。.]?$'),
      '',
    );
    // Older responses may have an explicit preview. New narratives use
    // the opening sentence, without changing the full text or any quote.
    final standalone =
        intro.isEmpty &&
        keyPoints.isEmpty &&
        conclusions.isEmpty &&
        tasks.isEmpty &&
        openQuestions.isEmpty &&
        additionalSections.isEmpty;
    final lead = standalone ? _openingSentence(line) : line;
    return lead.replaceFirst(_period, '') == suggestedTitle ? '' : lead;
  }

  static String _openingSentence(String text) {
    // A decimal point or a period inside a URL is not a sentence break.
    // If punctuation is ambiguous, let the one-line list handle overflow.
    final stop = _sentenceBreak.firstMatch(text);
    if (stop == null) return text;
    final first = text.substring(0, stop.end);
    if (first.contains(RegExp(r'[「“"]')) ||
        _abbreviation.hasMatch(first) ||
        _qualification.hasMatch(text.substring(stop.end))) {
      return text;
    }
    return first;
  }

  static final _sentenceBreak = RegExp(
    r'(?:[。！？]|[.!?](?=\s))(?=\s*[\p{L}\p{N}])',
    unicode: true,
  );
  static final _abbreviation = RegExp(
    r'\b(?:[a-z]|mr|mrs|ms|dr|prof|st|etc)\.$',
    caseSensitive: false,
  );
  static final _qualification = RegExp(
    r'^\s*(?:但|不过|仅|除非|前提|更正|改为|实际|最终|(?:but|unless|except|only|however|correction)\b)',
    caseSensitive: false,
  );

  static final _period = RegExp(r'[。.]$');
  static const _emptyFields = {
    '未提及',
    '暂无任务',
    '无明确事项',
    '无明确待办任务',
    '无待办事项',
    '无待定事项',
    '无尚需确认的问题',
    '无已确认的决定事项',
    '无已确认的决定事项（此为叙事记录）',
    '此为叙事记录',
    'not mentioned',
    'no action items',
    'no explicit action items',
    'no open questions',
    'no confirmed decisions',
    'no confirmed decisions (this is a narrative)',
  };

  /// Only a distinct topic is eligible for the first automatic rename.
  String? validTitle(String original) {
    final value = suggestedTitle;
    final normalized = value.toLowerCase().replaceAll(_punctuation, '');
    if (normalized.isEmpty ||
        normalized == original.toLowerCase().replaceAll(_punctuation, '') ||
        _placeholder.hasMatch(normalized) ||
        _technical.hasMatch(value) ||
        _dateOnly.hasMatch(value) ||
        !RegExp(r'\p{L}', unicode: true).hasMatch(value) ||
        RegExp(r'[\x00-\x1f]|://|^#').hasMatch(value)) {
      return null;
    }
    return value;
  }

  // Ignore model commentary in the suggested name and one-line preview.
  // Keep the complete original reply in the detail view and in storage.
  static final _technical = RegExp(
    r'^(?:(?:本次|该|此)?(?:记录|录音)?(?:为|是|基于|根据|来自)?(?:实时原文|精修文字|转写文字|转写原文)(?:快照|层|摘要|总结|内容|[，。]|$)|'
    r'(?:文本层|正文字段|该记录正文极短|转写内容过短|文字内容不足)|'
    r'(?:this (?:recording|record) is (?:a )?)?(?:live|refined|real[- ]time) transcript (?:snapshot|layer|summary)\b)',
    caseSensitive: false,
  );
  static final _punctuation = RegExp(r'[\s\p{P}\p{S}]', unicode: true);
  static final _placeholder = RegExp(
    r'^(?:(?:未命名|无标题|新的?|这条|本次|语音|音频|ai)?(?:录音|记录|音频|录音标题|录音内容|录音总结|会议记录|会议纪要|标题|总结)|未命名|无标题|暂无|无|无法确定|untitled(?:recording|note|audio)?|(?:new)?recording(?:title|summary)?|title|none|null|na)$',
  );
  static final _dateOnly = RegExp(
    r'^(?:(?:recording(?: on)?|录音|记录)\s*)?(?:(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s*)?[\d年月日时分秒 :：,./_-]+(?:的?\s*(?:录音|记录|recording))?$',
    caseSensitive: false,
  );

  static List<String> _headings(AppLocalizations s) => [
    s.aiSuggestedRecordingTitle,
    s.keyTakeaway,
    s.overview,
    s.keyPoints419,
    s.conclusions420,
    s.summaryTasks,
    s.summaryOpenQuestions,
  ];

  static int _itemCount(String value) {
    final count = value
        .split('\n')
        .where((line) => RegExp(r'^\s*[-*+]\s+').hasMatch(line))
        .length;
    return count == 0 && value.trim().isNotEmpty ? 1 : count;
  }
}

String _plainSummaryText(String value) {
  final plain = value
      .replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  // Only unwrap an outer Markdown pair. Underscores in identifiers and
  // punctuation inside verbatim quotations are part of the content.
  final wrapped = RegExp(r'^(\*\*|__|\x60|\*|_)(.+)\1$').firstMatch(plain);
  return wrapped?.group(2)?.trim() ?? plain;
}

RecordingSummaryText? latestRecordingSummary(AiDocument document) {
  for (final run in document.runs.reversed) {
    if (run.kind == AiRunKind.summary && run.status == AiRunStatus.complete) {
      return RecordingSummaryText.tryParse(run.text);
    }
  }
  return null;
}
