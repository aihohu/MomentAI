import 'ai_citation.dart';

/// Local lookup only. Whitespace is removed for uniqueness checks, then each
/// contributing substring must still match verbatim, including interior spaces.
class AiQuoteIndex {
  AiQuoteIndex(this.sessionId, this.title, String text, this._rows)
    : _sent = _Compact(text) {
    final buffer = StringBuffer();
    for (final row in _rows) {
      _starts.add(buffer.length);
      buffer.write(_Compact.strip(row.text));
      if (!_ids.add(row.segmentId)) _duplicates.add(row.segmentId);
    }
    _indexed = buffer.toString();
  }

  final String sessionId, title;
  final List<AiSourceSegment> _rows;
  final _Compact _sent;
  final _starts = <int>[];
  final _ids = <String>{}, _duplicates = <String>{};
  late final String _indexed;
  final _cache = <String, AiCitation?>{};

  bool contains(String quote) => _sent.key.contains(_Compact.strip(quote));

  AiCitation? resolve(String quote) {
    if (_cache.containsKey(quote)) return _cache[quote];
    final citation = _resolve(quote);
    if (_cache.length >= 64) _cache.remove(_cache.keys.first);
    return _cache[quote] = citation;
  }

  AiCitation? _resolve(String quote) {
    final input = _Compact(quote);
    if (input.key.isEmpty || sessionId.isEmpty) return null;
    final sent = _sent.key.indexOf(input.key);
    final start = _indexed.indexOf(input.key);
    if (sent < 0 ||
        sent != _sent.key.lastIndexOf(input.key) ||
        start < 0 ||
        start != _indexed.lastIndexOf(input.key)) {
      return null;
    }
    final first = _starts.lastIndexWhere((at) => at <= start);
    if (first < 0) return null;
    var consumed = 0;
    final parts = <AiSourceSegment>[];
    int? offset;
    for (var i = first; i < _rows.length && consumed < input.key.length; i++) {
      final row = _rows[i];
      if (row.segmentId.isEmpty ||
          row.startSample < 0 ||
          _duplicates.contains(row.segmentId) ||
          parts.length >= AiCitation.maxSegments) {
        return null;
      }
      if (parts.isNotEmpty && !row.follows(parts.last)) {
        return null;
      }
      final part = _Compact(row.text);
      final begin = i == first ? start - _starts[i] : 0;
      final count = (input.key.length - consumed).clamp(
        0,
        part.key.length - begin,
      );
      if (count == 0) return null;
      // Only whitespace at a verified row boundary may differ. In particular
      // "1 79" inside a price does not match "179".
      final raw = part.slice(begin, count);
      if (raw != input.slice(consumed, count) ||
          raw != _sent.slice(sent + consumed, count)) {
        return null;
      }
      offset ??= part.positions[begin];
      consumed += count;
      parts.add(row);
    }
    if (offset == null || consumed != input.key.length) return null;
    return AiCitation.fromPassage(sessionId, title, parts, offset);
  }
}

class _Compact {
  _Compact(this.text) {
    for (final token in _visible.allMatches(text)) {
      for (var i = token.start; i < token.end; i++) {
        positions.add(i);
      }
    }
  }
  static final _visible = RegExp(r'\S+');
  static final _space = RegExp(r'\s+');
  static String strip(String text) => text.replaceAll(_space, '');
  final String text;
  final positions = <int>[];
  late final String key = strip(text);
  String slice(int start, int count) =>
      text.substring(positions[start], positions[start + count - 1] + 1);
}
