import '../core/ai/ai_models.dart';
import '../l10n/app_localization.dart';

class RecordingSummaryText {
  const RecordingSummaryText({
    required this.headline,
    required this.suggestedTitle,
    required this.overview,
    required this.keyPoints,
    required this.conclusions,
  });

  final String suggestedTitle;
  final String headline;
  final String overview;
  final String keyPoints;
  final String conclusions;

  int get keyPointCount => _itemCount(keyPoints);
  int get conclusionCount => _itemCount(conclusions);

  static RecordingSummaryText? tryParse(String markdown) {
    final sections = <String, List<String>>{};
    String? current;
    final heading = RegExp(r'^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$');
    for (final line in markdown.split('\n')) {
      final match = heading.firstMatch(line);
      if (match != null) {
        current = match.group(1)!.trim();
        sections.putIfAbsent(current, () => <String>[]);
      } else if (current != null) {
        sections[current]!.add(line);
      }
    }
    String read(String Function(AppLocalizations) title) {
      for (final locale in AppLocalizations.supportedLocales) {
        final text = sections[title(lookupAppLocalizations(locale))]
            ?.join('\n')
            .trim();
        if (text != null && text.isNotEmpty) return text;
      }
      return '';
    }

    final headline = _plainSummaryText(read((strings) => strings.keyTakeaway));
    final overview = read((strings) => strings.overview);
    final keyPoints = read((strings) => strings.keyPoints419);
    final conclusions = read((strings) => strings.conclusions420);
    if (headline.isEmpty ||
        overview.isEmpty ||
        keyPoints.isEmpty ||
        conclusions.isEmpty) {
      return null;
    }
    return RecordingSummaryText(
      suggestedTitle: _plainSummaryText(
        read((s) => s.aiSuggestedRecordingTitle),
      ),
      headline: headline,
      overview: overview,
      keyPoints: keyPoints,
      conclusions: conclusions,
    );
  }

  static int _itemCount(String value) {
    final count = value
        .split('\n')
        .where((line) => RegExp(r'^\s*[-*+]\s+').hasMatch(line))
        .length;
    return count == 0 && value.trim().isNotEmpty ? 1 : count;
  }
}

String _plainSummaryText(String value) => value
    .replaceAll(RegExp(r'[*_`]+'), '')
    .replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

RecordingSummaryText? latestRecordingSummary(AiDocument document) {
  for (final run in document.runs.reversed) {
    if (run.kind == AiRunKind.summary && run.status == AiRunStatus.complete) {
      return RecordingSummaryText.tryParse(run.text);
    }
  }
  return null;
}
