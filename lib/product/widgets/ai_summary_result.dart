import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_request.dart';
import '../../core/ai/summary_diagnostics.dart';
import '../../l10n/app_localization.dart';
import '../ai_formatters.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../recording_summary_text.dart';
import 'ai_markdown_view.dart';

class AiSummaryResult extends StatefulWidget {
  const AiSummaryResult({
    super.key,
    this.source,
    this.onPlay,
    this.actions,
    required this.run,
    required this.sourceChanged,
  });

  final AiSourceSnapshot? source;
  final Widget? actions;
  final Future<void> Function(AiCitation)? onPlay;
  final AiRun run;
  final bool sourceChanged;

  @override
  State<AiSummaryResult> createState() => _AiSummaryResultState();
}

class _AiSummaryResultState extends State<AiSummaryResult> {
  // SelectableText has its own scrollable. It must never restore or overwrite
  // the outer detail list's saved offset when the result changes layout.
  final _storage = PageStorageBucket();
  late Widget _body = _buildBody();

  String? _shown;
  String? _parsedText;
  bool? _parsedPreview;
  RecordingSummaryText? _parsed;

  void _reportFirstFrame(String id) {
    if (_shown == id) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.run.id != id ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      final body = context.findRenderObject();
      final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
      if (body is! RenderBox || !body.hasSize || body.size.isEmpty) return;
      if (viewport is RenderBox &&
          !(body.localToGlobal(Offset.zero) & body.size).overlaps(
            viewport.localToGlobal(Offset.zero) & viewport.size,
          )) {
        return;
      }
      _shown = id;
      markSummaryVisible(id);
    });
  }

  Widget _buildBody() {
    final run = widget.run;
    final streaming = run.status == AiRunStatus.running;
    if (streaming || run.status == AiRunStatus.complete) {
      if (run.text != _parsedText || streaming != _parsedPreview) {
        _parsedText = run.text;
        _parsedPreview = streaming;
        _parsed = RecordingSummaryText.tryParse(
          streaming ? _previewText(run.text) : run.text,
          preview: streaming,
        );
      }
    } else {
      _parsed = null;
      _parsedText = null;
    }
    final document = _parsed;
    if (document == null && streaming) {
      final value = _previewText(run.text);
      if (_waitingForBody(value)) return const SizedBox.shrink();
      _reportFirstFrame(run.id);
      return _UnstructuredSummary(
        actions: widget.actions,
        run: run,
        sourceChanged: widget.sourceChanged,
        preview: _SummaryPreview(text: value),
      );
    }
    if (run.text.trim().isNotEmpty) _reportFirstFrame(run.id);
    final source = widget.source;
    final quotes = <String, AiCitation>{};
    // Evidence belongs to the saved answer, independently of its layout.
    if (run.kind == AiRunKind.summary &&
        (streaming || run.status == AiRunStatus.complete) &&
        source != null &&
        !widget.sourceChanged &&
        widget.onPlay != null &&
        run.promptVersion >= aiSummaryCitationVersion &&
        (streaming || run.citations.isNotEmpty)) {
      for (final entry in AiPreparedRequest.summaryQuotes(
        source,
        run.text,
      ).entries) {
        final current = entry.value;
        if (streaming || run.citations.any(current.samePassage)) {
          quotes[entry.key] = current;
        }
      }
    }
    void play(AiCitation citation) => widget.onPlay?.call(citation);
    if (document == null) {
      return _UnstructuredSummary(
        actions: widget.actions,
        run: run,
        sourceChanged: widget.sourceChanged,
        playback: quotes.isEmpty ? null : _PlaybackLinks(quotes.values, play),
      );
    }
    return _StructuredSummary(
      quotes: quotes,
      actions: widget.actions,
      onPlay: play,
      run: run,
      document: document,
      sourceChanged: widget.sourceChanged,
    );
  }

  @override
  void didUpdateWidget(covariant AiSummaryResult oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.actions != widget.actions ||
        oldWidget.run != widget.run ||
        oldWidget.source != widget.source ||
        (oldWidget.onPlay == null) != (widget.onPlay == null) ||
        oldWidget.sourceChanged != widget.sourceChanged) {
      _body = _buildBody();
    }
  }

  @override
  Widget build(BuildContext context) =>
      PageStorage(bucket: _storage, child: _body);
}

// Title metadata is not a body paragraph. Buffer an incomplete heading or
// bold marker instead of flashing Markdown syntax on the first few tokens.
bool _waitingForBody(String text) {
  final value = text.trimLeft();
  if (value.isEmpty) return true;
  if (!value.startsWith('#')) return false;
  final lineEnd = value.indexOf('\n');
  if (lineEnd < 0) return true;
  final heading = value
      .substring(0, lineEnd)
      .replaceFirst(RegExp(r'^#{1,6}\s*'), '')
      .trim();
  if (!RecordingSummaryText.isKnownHeading(heading)) return false;
  final tail = value.substring(lineEnd + 1).trimLeft();
  if (!RecordingSummaryText.isTitleHeading(heading)) return tail.isEmpty;
  // Do not suppress an entire nonconforming response.
  return tail
      .split('\n')
      .skip(1)
      .every((line) => line.trim().isEmpty || line.trimLeft().startsWith('#'));
}

String _previewText(String text) {
  final start = text.lastIndexOf('\n') + 1;
  var last = text.substring(start);
  if (RegExp(r'^\s*(?:#{1,6}|[-*+])\s*$').hasMatch(last)) {
    return text.substring(0, start);
  }
  if (last.endsWith('*') && !last.endsWith('**')) {
    last = last.substring(0, last.length - 1);
  }
  if ('**'.allMatches(last).length.isOdd) {
    last = last.replaceRange(
      last.lastIndexOf('**'),
      last.lastIndexOf('**') + 2,
      '',
    );
  }
  return text.replaceRange(start, text.length, last);
}

/// Only the last block grows during streaming. Splitting on line breaks lets
/// Flutter reuse the layout of earlier paragraphs without splitting a word.
class _SummaryPreview extends StatefulWidget {
  const _SummaryPreview({required this.text});

  final String text;

  @override
  State<_SummaryPreview> createState() => _SummaryPreviewState();
}

class _SummaryPreviewState extends State<_SummaryPreview> {
  final _complete = <Widget>[];
  int _start = 0;

  @override
  void initState() {
    super.initState();
    _split();
  }

  @override
  void didUpdateWidget(_SummaryPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.text.startsWith(oldWidget.text)) {
      _complete.clear();
      _start = 0;
    }
    _split();
  }

  void _split() {
    const blockSize = 512;
    final text = widget.text;
    while (_start + blockSize < text.length) {
      final end = text.indexOf('\n', _start + blockSize);
      if (end < 0) break;
      _complete.add(_PreviewBlock(text.substring(_start, end)));
      _start = end + 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.text.isEmpty) return const SizedBox.shrink();
    return SelectionArea(
      child: DefaultTextStyle(
        style: context.productReadingBody,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ..._complete,
            if (_start < widget.text.length)
              _PreviewBlock(widget.text.substring(_start)),
          ],
        ),
      ),
    );
  }
}

class _PreviewBlock extends StatelessWidget {
  const _PreviewBlock(this.value);
  final String value;

  // The summary template uses headings, bullets and emphasis. Keep these
  // readable without building interactive Markdown nodes for every token.
  static final _markers = RegExp(
    r'^#{1,6}[ \t]+([^\r\n]+)|^[-*+][ \t]+|\*\*([^*\r\n]+)\*\*',
    multiLine: true,
  );

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    var offset = 0;
    for (final match in _markers.allMatches(value)) {
      if (match.start > offset) {
        spans.add(TextSpan(text: value.substring(offset, match.start)));
      }
      spans.add(
        TextSpan(
          text: match[1] ?? match[2] ?? '• ',
          style: match[1] != null
              ? context.productSectionTitle
              : match[2] != null
              ? const TextStyle(fontWeight: FontWeight.w600)
              : null,
        ),
      );
      offset = match.end;
    }
    if (offset == 0) return Text(value);
    if (offset < value.length) {
      spans.add(TextSpan(text: value.substring(offset)));
    }
    return Text.rich(TextSpan(children: spans));
  }
}

/// Completed paragraphs keep their parsed Markdown and selectable text.
/// Only the trailing paragraph needs layout as the answer grows.
class _SummaryParagraph extends StatefulWidget {
  const _SummaryParagraph(this.text);
  final String text;

  @override
  State<_SummaryParagraph> createState() => _SummaryParagraphState();
}

class _SummaryParagraphState extends State<_SummaryParagraph> {
  late AiMarkdownView _body = AiMarkdownView(data: widget.text, compact: true);

  @override
  void didUpdateWidget(_SummaryParagraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _body = AiMarkdownView(data: widget.text, compact: true);
    }
  }

  @override
  Widget build(BuildContext context) => _body;
}

class _StructuredSummary extends StatelessWidget {
  const _StructuredSummary({
    required this.run,
    required this.document,
    required this.quotes,
    required this.onPlay,
    required this.actions,
    required this.sourceChanged,
  });

  final AiRun run;
  final RecordingSummaryText document;
  final Widget? actions;
  final Map<String, AiCitation> quotes;
  final ValueChanged<AiCitation> onPlay;

  Widget _links(String text, _LinkPositions positions) {
    final times = <int, AiCitation>{
      for (final entry in quotes.entries)
        if (text.contains(entry.key)) entry.value.playbackSample: entry.value,
    };
    if (times.isEmpty) return const SizedBox.shrink();
    final previous = positions.previous;
    positions.remaining.removeWhere((time, _) => times.containsKey(time));
    // Consecutive passages can cite different words in the same segment.
    // Preserve local access again after a change of topic or source.
    final targets = times.keys.toSet();
    times.removeWhere((time, _) => previous.contains(time));
    previous
      ..clear()
      ..addAll(targets);
    if (times.isEmpty) return const SizedBox.shrink();
    return _PlaybackLinks(
      times.values,
      run.status == AiRunStatus.running ? null : onPlay,
    );
  }

  List<Widget> _section(
    BuildContext context,
    String title,
    String text,
    _LinkPositions positions,
  ) {
    if (text.isEmpty) return const [];
    final paragraphs = text.split(RegExp(r'\n(?=[-*+] )'));
    return [
      const SizedBox(height: 20),
      Text(title, style: context.productSectionTitle),
      for (final block in paragraphs) ...[
        const SizedBox(height: 8),
        _SummaryParagraph(block),
        _links(block, positions),
      ],
    ];
  }

  final bool sourceChanged;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final positions = _LinkPositions(quotes.values);
    return Column(
      key: const Key('ai-summary-structured'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sourceChanged) const _SourceChangedNotice(),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText(
                  document.headline.replaceAllMapped(
                    RegExp(r'\*\*([^*\n]+)\*\*'),
                    (m) => m[1]!,
                  ),
                  // A narrative uses the same field as a short takeaway.
                  // Base its style on the text, never on streaming status or
                  // later headings that would reflow an already visible lead.
                  style: document.headline.runes.skip(40).isNotEmpty
                      ? context.productReadingBody
                      : Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
            ?actions,
          ],
        ),
        _links(document.rawHeadline, positions),
        if (document.overview.isNotEmpty) ...[
          const SizedBox(height: 12),
          _SummaryParagraph(document.overview),
          _links(document.overview, positions),
        ],
        // Keep the section order and deduplication of older results.
        if (run.promptVersion < 8)
          ..._section(
            context,
            l10n.keyPoints419,
            document.keyPoints,
            positions,
          ),
        ..._section(
          context,
          l10n.conclusions420,
          document.conclusions,
          positions,
        ),
        if (run.promptVersion >= 8)
          ..._section(
            context,
            l10n.keyPoints419,
            document.keyPoints,
            positions,
          ),
        ..._section(context, l10n.summaryTasks, document.tasks, positions),
        ..._section(
          context,
          l10n.summaryOpenQuestions,
          document.openQuestions,
          positions,
        ),
        for (final section in document.additionalSections)
          ..._section(context, section.heading, section.body, positions),
        // A quote may span a Markdown block boundary or a hidden duplicate.
        if (run.status == AiRunStatus.complete &&
            positions.remaining.isNotEmpty)
          _PlaybackLinks(positions.remaining.values, onPlay),
        // The progress bar already occupies this space during generation.
        if (run.status != AiRunStatus.running)
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ProductMetrics.touchTarget,
            ),
            child: _SummaryFooter(model: run.model),
          ),
      ],
    );
  }
}

class _LinkPositions {
  _LinkPositions(Iterable<AiCitation> citations)
    : remaining = {
        for (final citation in citations) citation.playbackSample: citation,
      };

  final previous = <int>{};
  final Map<int, AiCitation> remaining;
}

class _PlaybackLinks extends StatelessWidget {
  const _PlaybackLinks(this.citations, this.onPlay);

  final Iterable<AiCitation> citations;
  final ValueChanged<AiCitation>? onPlay;

  @override
  Widget build(BuildContext context) {
    final label = context.strings.summaryPlaySource;
    final times = <int, AiCitation>{
      for (final citation in citations) citation.playbackSample: citation,
    };
    return Wrap(
      children: [
        for (final citation in times.values)
          TextButton.icon(
            onPressed: onPlay == null ? null : () => onPlay!(citation),
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text('$label ${_playbackTime(citation.playbackSample)}'),
          ),
      ],
    );
  }

  String _playbackTime(int samples) {
    final time = formatDuration(samples ~/ 16);
    return time.startsWith('00:') ? time.substring(3) : time;
  }
}

class _UnstructuredSummary extends StatelessWidget {
  const _UnstructuredSummary({
    required this.run,
    required this.sourceChanged,
    this.actions,
    this.preview,
    this.playback,
  });
  final Widget? playback;
  final Widget? actions;
  final Widget? preview;
  final AiRun run;
  final bool sourceChanged;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Container(
      key: Key('ai-run-${run.id}'),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
      decoration: BoxDecoration(
        color: context.productColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: context.productColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (sourceChanged) const _SourceChangedNotice(),
          if (actions != null)
            Align(alignment: AlignmentDirectional.centerEnd, child: actions),
          if (preview != null)
            preview!
          else if (run.text.isNotEmpty)
            AiMarkdownView(data: run.text),
          ?playback,
          if (run.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                run.error!,
                style: TextStyle(color: context.productColors.error),
              ),
            ),
          if (preview == null) _SummaryFooter(model: aiRunLabel(run)),
        ],
      ),
    );
  }
}

class _SourceChangedNotice extends StatelessWidget {
  const _SourceChangedNotice();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: ProductMetrics.itemGap),
    child: Text(
      context.strings.theRecordingTextOrSpeakersHaveChanged,
      style: TextStyle(color: context.productColors.tertiary),
    ),
  );
}

class _SummaryFooter extends StatelessWidget {
  const _SummaryFooter({required this.model});

  final String model;

  @override
  Widget build(BuildContext context) {
    final muted = context.productColors.onSurfaceVariant;
    final style = TextStyle(color: muted, fontSize: 12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: ProductMetrics.inlineGap),
        const Divider(height: 1),
        const SizedBox(height: 6),
        Row(
          children: [
            Icon(Icons.smart_toy_outlined, size: 14, color: muted),
            const SizedBox(width: 6),
            Expanded(child: Text(model, style: style)),
          ],
        ),
      ],
    );
  }
}
