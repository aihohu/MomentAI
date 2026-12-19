import 'package:flutter/material.dart';

import '../local_search.dart';
import '../product_theme.dart';

class SearchHighlightedText extends StatelessWidget {
  const SearchHighlightedText(
    this.text, {
    super.key,
    required this.query,
    this.activeRange,
    this.citationRange,
    this.style,
    this.maxLines,
  });

  final String text;
  final String query;
  final SearchTextRange? activeRange;
  final SearchTextRange? citationRange;
  final TextStyle? style;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final citation = citationRange;
    if (citation != null &&
        citation.start >= 0 &&
        citation.end <= text.length &&
        citation.start < citation.end) {
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(text: text.substring(0, citation.start)),
            TextSpan(
              text: text.substring(citation.start, citation.end),
              style: TextStyle(
                backgroundColor: context.productColors.primaryContainer,
              ),
            ),
            TextSpan(text: text.substring(citation.end)),
          ],
        ),
        style: style,
      );
    }
    final matches = searchTextRanges(text, query);
    if (matches.isEmpty) {
      return Text(
        text,
        style: style,
        maxLines: maxLines,
        overflow: maxLines == null ? null : TextOverflow.ellipsis,
      );
    }
    return Text.rich(
      searchHighlightedSpan(context, text, matches, activeRange: activeRange),
      style: style,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
    );
  }
}

TextSpan searchHighlightedSpan(
  BuildContext context,
  String text,
  List<SearchTextRange> matches, {
  SearchTextRange? activeRange,
}) {
  final spans = <TextSpan>[];
  var offset = 0;
  for (final match in matches) {
    if (match.start > offset) {
      spans.add(TextSpan(text: text.substring(offset, match.start)));
    }
    spans.add(
      TextSpan(
        text: text.substring(match.start, match.end),
        style: TextStyle(
          color: match.start == activeRange?.start
              ? context.productColors.onTertiary
              : context.productColors.onSurface,
          backgroundColor: match.start == activeRange?.start
              ? context.productColors.tertiary
              : context.productColors.tertiaryContainer,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    offset = match.end;
  }
  if (offset < text.length) spans.add(TextSpan(text: text.substring(offset)));
  return TextSpan(children: spans);
}
