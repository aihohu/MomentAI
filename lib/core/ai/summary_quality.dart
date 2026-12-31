import 'dart:convert';

/// A conservative check of the provider's *answer*, never its private reasoning.
/// This is per request. No text is logged or rewritten, including on failure.
class SummaryQuality {
  SummaryQuality(this._source);

  final String _source;
  int _checked = 0;
  bool _held = false;
  static final _process = [
    RegExp(
      r'(?:再读|重读|重新阅读)(?:一遍)?(?:用户|系统|总结)?(?:的)?(?:指令|提示词|要求)|\bre-?read (?:the |my )?(?:instructions|prompt)\b',
      caseSensitive: false,
    ),
    RegExp(
      r'(?:重新|再次)(?:审视|检查|分析|理解)(?:一下)?(?:这段|用户的|上述)?(?:文本|原文|转写|指令|提示词)|\bre-?examine the (?:transcript|text|prompt)\b',
      caseSensitive: false,
    ),
    RegExp(
      r'我(?:应该|需要|必须|得)(?:先|再|重新)?(?:分析|理解|遵循|考虑|检查|确认)(?:一下)?(?:这个|用户的?|系统的?)?(?:原文|文本|提示词|指令|要求|意图)|\bi (?:need to|must|should) (?:follow|analyze|interpret|check) (?:the |my )?(?:user|instructions|prompt)\b',
      caseSensitive: false,
    ),
    RegExp(
      r'(?:根据|遵循|按照)(?:系统|用户|上述)?(?:的)?(?:提示词|指令)(?:要求)?|(?:提示词|系统指令|用户指令)(?:中|里)?(?:明确)?要求|\b(?:the prompt|the user) (?:asks|instructs|requires) me\b',
      caseSensitive: false,
    ),
    RegExp(r'<think(?:ing)?>', caseSensitive: false),
  ];

  // A recording can itself be about prompting, editing or testing an AI.
  // Don't scan a long recording on the first token. Check only patterns
  // actually observed in the output, at most once per pattern.
  final _echoed = <RegExp, bool>{};
  bool _inSource(RegExp pattern) =>
      _echoed.putIfAbsent(pattern, () => pattern.hasMatch(_source));

  /// Pause just the preview on a possible leak. Check a bounded overlap so a
  /// phrase split between SSE events is also noticed. The terminal check sees
  /// the complete answer and can release a false positive in full.
  bool holdPreview(String text) {
    if (_held || text.length == _checked) return _held;
    final from = _checked > 80 ? _checked - 80 : 0;
    _checked = text.length;
    _held = _process.any(
      (p) => p.allMatches(text, from).isNotEmpty && !_inSource(p),
    );
    return _held;
  }

  bool _disproportionate(String text) =>
      text.length > 480 && text.length > _source.length * 2;

  bool hasProcessLeak(String text) {
    var kinds = 0, occurrences = 0;
    for (final pattern in _process) {
      final count = pattern.allMatches(text).take(4).length;
      if (count == 0 || _inSource(pattern)) continue;
      kinds++;
      occurrences += count;
    }
    return kinds >= 2 && (_disproportionate(text) || occurrences >= 4);
  }

  bool needsReview(String text) {
    if (hasProcessLeak(text) ||
        _brokenStructure(text, _disproportionate(text))) {
      return true;
    }
    return _contradictsCorrection(text);
  }

  static final _heading = RegExp(r'^#{1,6}\s+');
  static final _placeholder = RegExp(
    r'^[-* ]*(?:无|暂无|未提及|无待办任务|无待定事项|无主要结论|待填写|n/a|none|not mentioned)[。.]?$',
    caseSensitive: false,
  );

  // Don't require a particular template from local or custom providers.
  // A title alone plus several empty sections isn't a summary. Repetition
  // needs both excess length and the same large block dominating the output.
  bool _brokenStructure(String text, bool long) {
    final blocks = <String, int>{};
    var headings = 0, placeholders = 0;
    var onlyScaffold = true;
    var title = false;
    for (final item in LineSplitter.split(text)) {
      final line = item.trim();
      if (line.isEmpty) continue;
      if (_heading.hasMatch(line)) {
        headings++;
        final name = line.replaceFirst(_heading, '').trim().toLowerCase();
        title = headings == 1 && (name == '录音标题' || name == 'recording title');
        continue;
      }
      if (title) {
        title = false;
        continue;
      }
      if (_placeholder.hasMatch(line)) {
        placeholders++;
        continue;
      }
      onlyScaffold = false;
      if (long && line.length >= 36) {
        final n = blocks.update(line, (v) => v + 1, ifAbsent: () => 1);
        if (n >= 3 &&
            n * line.length > text.length ~/ 2 &&
            !_source.contains(line)) {
          return true;
        }
      }
    }
    return headings >= 3 && onlyScaffold && placeholders >= 2;
  }

  // Only handle an unambiguous immediate correction of one dated event.
  // No "last number wins", no comparison across unrelated adjacent events.
  static const _date = r'([0-9一二三四五六七八九十]{1,2}月[0-9一二三四五六七八九十]{1,3})[日号]';
  static final _correction = RegExp(
    r'(?:最终决定|最终确认|已确定|确定将|决定将)将?(?:[\u4e00-\u9fff]{0,8}?)'
    r'(上市|发售|发布|交付|开业|投产|签约)(?:时间|日期|日)?(调整为|改为|定为|定在)'
    '$_date[。，,！!]+(?:呃|嗯|不对|说错了|更正)[，,。]*\\2$_date',
  );
  static final _uncertain = RegExp(
    r'如果|拟定|未定|未确定|另议|待定|待确认|尚未|建议|可能|备选|方案[AB甲乙]|暂定|有争议|推翻|否定|并非|更正为',
  );
  static final _digits = RegExp(r'[一二三四五六七八九十]{1,3}(?=[月日号])');

  static String _dates(String value) =>
      value.replaceAll(RegExp(r'\s+'), '').replaceAllMapped(_digits, (m) {
        int digit(String char) => '〇一二三四五六七八九'.indexOf(char);
        final parts = m[0]!.split('十');
        if (parts.length == 1) {
          return digit(parts.first) > 0 ? digit(parts.first).toString() : m[0]!;
        }
        if (parts.length != 2) return m[0]!;
        final tens = parts.first.isEmpty ? 1 : digit(parts.first);
        final ones = parts.last.isEmpty ? 0 : digit(parts.last);
        return tens > 0 && ones >= 0 ? (10 * tens + ones).toString() : m[0]!;
      });

  bool _contradictsCorrection(String text) {
    if (!_source.contains('月') || !text.contains('月')) return false;
    final source = _dates(_source);
    final corrections = _correction.allMatches(source).take(2).toList();
    if (corrections.length != 1) return false;
    final match = corrections.single;
    final subject = match[1]!, old = match[3]!, revised = match[4]!;
    if (old == revised ||
        subject.allMatches(source).length != 1 ||
        old.allMatches(source).length != 1 ||
        _uncertain.hasMatch(source)) {
      return false;
    }
    final answer = _dates(text.replaceAll('\n', '。'));
    if (_uncertain.hasMatch(answer)) return false;
    // Whole, affirmative final claims only. An explanation, quote of an old
    // value, alternatives or a date attached to a different event is not proof.
    final claim = RegExp(
      '(?:^|[。！；：#-])(?:最终)?(?:确定|确认|决定)?(?:正式)?'
      '(?:$subject(?:日期|时间|日)?(?:为|定为|定在|调整为|：|:)?$old[号日]|'
      '$old[日号]正式$subject)(?=[。！；]|\$)',
    );
    return claim.hasMatch(answer);
  }
}
