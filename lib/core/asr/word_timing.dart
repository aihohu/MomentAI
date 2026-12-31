import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../domain/transcript/refined_full_text.dart';

/// Verified character positions in a transcript. Times are absolute 16 kHz
/// samples. Never interpolate a word position from the length of the text.
typedef WordStarts = Map<int, int>;

/// Short-lived timing hints for live recognition. Neither text nor audio nor
/// recognized words are kept here. Eviction simply restores sentence playback.
class LiveWordTiming {
  static final recent = LiveWordTiming();
  final _entries = <Digest, WordStarts>{};
  int _count = 0;

  static Digest _key(String id, int start, int end, String text) =>
      sha256.convert(utf8.encode(jsonEncode([id, start, end, text])));

  WordStarts read(String id, int start, int end, String text) =>
      _entries[_key(id, start, end, text)] ?? const {};

  void remember(
    String id,
    int start,
    int end,
    String text,
    int taskStart,
    Object? words,
  ) {
    if (id.isEmpty ||
        taskStart < 0 ||
        start < taskStart ||
        end <= start ||
        words is! List ||
        words.isEmpty ||
        words.length > 4096) {
      return;
    }
    final index = _WordIndex(text);
    var previousEnd = start;
    for (final word in words) {
      if (word is! Map) return;
      final beginMs = word['begin_time'], endMs = word['end_time'];
      final value = word['text'], punctuation = word['punctuation'];
      if (value is! String || (punctuation != null && punctuation is! String)) {
        return;
      }
      // A standalone punctuation mark can be untimed or zero length.
      // Check its exact position, but never treat it as speech or as a cue.
      final token = value.trim();
      final mark = punctuation is String ? punctuation : '';
      if (token.isEmpty || _WordIndex.isPunctuation(token)) {
        if (!index.add('', 0, punctuation: token + mark)) return;
        continue;
      }
      if (beginMs is! int ||
          endMs is! int ||
          beginMs < 0 ||
          endMs <= beginMs ||
          endMs > (end - taskStart) ~/ 16) {
        return;
      }
      final sample = taskStart + beginMs * 16;
      if (sample < previousEnd ||
          !index.add(token, sample, punctuation: mark)) {
        return;
      }
      previousEnd = taskStart + endMs * 16;
    }
    final hint = index.validated();
    if (hint.isEmpty) return;
    final key = _key(id, start, end, text);
    _count -= _entries.remove(key)?.length ?? 0;
    _entries[key] = hint;
    _count += hint.length;
    while (_count > 32768 || _entries.length > 1024) {
      _count -= _entries.remove(_entries.keys.first)!.length;
    }
  }
}

/// The refinements already store decoded token times. Ignore boundary padding,
/// partial windows, malformed time order and any text that does not align.
class RefinedWordTiming {
  RefinedWordTiming(this.tokens);
  final List<RefinedFullTextToken> tokens;
  late final _ordered = _check();
  bool _check() {
    var previous = -1;
    for (final token in tokens) {
      if (token.atSample < previous || token.atSample < 0) return false;
      previous = token.atSample;
    }
    return true;
  }

  WordStarts read(int start, int end, String text) {
    if (tokens.isEmpty || !_ordered) return const {};
    int low = 0, high = tokens.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (tokens[mid].atSample < start) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final index = _WordIndex(text);
    for (var i = low; i < tokens.length && tokens[i].atSample < end; i++) {
      final token = tokens[i];
      final raw = token.text.replaceAll('▁', ' ').replaceAll('@@', '').trim();
      if (raw.isNotEmpty && !index.add(raw, token.atSample)) return const {};
    }
    return index.validated();
  }
}

class _WordIndex {
  _WordIndex(this.text);
  final String text;
  int cursor = 0;
  final _starts = <int, int>{};
  static final _ideograph = RegExp(r'\p{Ideographic}', unicode: true);
  static final isPunctuation = RegExp(r'^\p{P}+$', unicode: true).hasMatch;
  bool add(String word, int sample, {String punctuation = ''}) {
    while (cursor < text.length && text[cursor].trim().isEmpty) {
      cursor++;
    }
    // Fun-ASR can send final punctuation in a separate empty word.
    // Verify its position without treating a punctuation mark as speech.
    if (word.isEmpty) {
      if (!isPunctuation(punctuation) ||
          !text.startsWith(punctuation, cursor)) {
        return false;
      }
      cursor += punctuation.length;
      return true;
    }
    if (!text.startsWith(word, cursor)) return false;
    _starts[cursor] = sample;
    // An unspaced Chinese phrase can start inside a multi-character token.
    // Use that exact token start, never interpolate a character timestamp.
    if (word.length > 1) {
      for (final mark in _ideograph.allMatches(word)) {
        _starts[cursor + mark.start] = sample;
      }
    }
    cursor += word.length;
    if (punctuation.isNotEmpty && text.startsWith(punctuation, cursor)) {
      cursor += punctuation.length;
    }
    return true;
  }

  WordStarts validated() =>
      _starts.isNotEmpty && text.substring(cursor).trim().isEmpty
      ? Map.unmodifiable(_starts)
      : const {};
}
