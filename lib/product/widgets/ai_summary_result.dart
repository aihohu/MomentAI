import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../l10n/app_localization.dart';
import '../ai_formatters.dart';
import '../product_theme.dart';
import '../recording_summary_text.dart';
import 'ai_markdown_view.dart';

class AiSummaryResult extends StatefulWidget {
  const AiSummaryResult({
    super.key,
    required this.run,
    required this.sourceChanged,
  });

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

  Widget _buildBody() {
    final run = widget.run;
    if (run.status == AiRunStatus.running) {
      return _SummaryPreview(text: run.text);
    }
    final document = run.status == AiRunStatus.complete
        ? RecordingSummaryText.tryParse(run.text)
        : null;
    if (document == null) {
      return _UnstructuredSummary(
        run: run,
        sourceChanged: widget.sourceChanged,
      );
    }
    return _StructuredSummary(
      run: run,
      document: document,
      sourceChanged: widget.sourceChanged,
    );
  }

  @override
  void didUpdateWidget(covariant AiSummaryResult oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.run != widget.run ||
        oldWidget.sourceChanged != widget.sourceChanged) {
      _body = _buildBody();
    }
  }

  @override
  Widget build(BuildContext context) =>
      PageStorage(bucket: _storage, child: _body);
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

class _StructuredSummary extends StatelessWidget {
  const _StructuredSummary({
    required this.run,
    required this.document,
    required this.sourceChanged,
  });

  final AiRun run;
  final RecordingSummaryText document;
  final bool sourceChanged;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Column(
      key: const Key('ai-summary-structured'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sourceChanged) const _SourceChangedNotice(),
        Container(
          padding: const EdgeInsets.all(ProductMetrics.gutter),
          decoration: BoxDecoration(
            color: context.productColors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(ProductMetrics.groupRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                document.suggestedTitle.isEmpty
                    ? l10n.keyTakeaway
                    : l10n.aiSuggestedRecordingTitle,
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 9),
              SelectableText(
                document.suggestedTitle.isEmpty
                    ? document.headline
                    : document.suggestedTitle,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (document.suggestedTitle.isNotEmpty) Text(document.headline),
              if (document.overview.isNotEmpty) ...[
                const SizedBox(height: 9),
                AiMarkdownView(data: document.overview, compact: true),
              ],
              const SizedBox(height: 15),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _SummaryTag(
                    l10n.keyPoints(document.keyPointCount.toString()),
                  ),
                  _SummaryTag(
                    l10n.conclusions(document.conclusionCount.toString()),
                  ),
                  _SummaryTag(
                    run.hasGaps ? l10n.contentHasGaps : l10n.noContentGaps,
                  ),
                ],
              ),
            ],
          ),
        ),
        _SummarySection(title: l10n.keyPoints419, markdown: document.keyPoints),
        _SummarySection(
          title: l10n.conclusions420,
          markdown: document.conclusions,
        ),
        _SummaryFooter(model: run.model, updatedAt: run.createdAt),
      ],
    );
  }
}

class _SummaryTag extends StatelessWidget {
  const _SummaryTag(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: context.productColors.surface,
      borderRadius: BorderRadius.circular(ProductMetrics.badgeRadius),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: context.productColors.onSurfaceVariant,
        fontSize: 12,
      ),
    ),
  );
}

class _SummarySection extends StatelessWidget {
  const _SummarySection({required this.title, required this.markdown});

  final String title;
  final String markdown;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 22, 2, 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: context.productSectionTitle),
        const SizedBox(height: 10),
        AiMarkdownView(data: markdown, compact: true),
      ],
    ),
  );
}

class _UnstructuredSummary extends StatelessWidget {
  const _UnstructuredSummary({required this.run, required this.sourceChanged});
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
          if (run.text.isNotEmpty) AiMarkdownView(data: run.text),
          if (run.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                run.error!,
                style: TextStyle(color: context.productColors.error),
              ),
            ),
          _SummaryFooter(model: aiRunLabel(run), totalTokens: run.totalTokens),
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
  const _SummaryFooter({required this.model, this.updatedAt, this.totalTokens});

  final String model;
  final DateTime? updatedAt;
  final int? totalTokens;

  @override
  Widget build(BuildContext context) {
    final muted = context.productColors.onSurfaceVariant;
    final style = TextStyle(color: muted, fontSize: 12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 18),
        const Divider(height: 1),
        const SizedBox(height: ProductMetrics.itemGap),
        Row(
          children: [
            Icon(Icons.smart_toy_outlined, size: 14, color: muted),
            const SizedBox(width: 6),
            Expanded(child: Text(model, style: style)),
            if (updatedAt case final time?)
              Flexible(
                child: Text(
                  l10n.updated(formatConversationTime(time)),
                  textAlign: TextAlign.end,
                  style: style,
                ),
              )
            else if (totalTokens != null)
              Text('$totalTokens tokens', style: style),
          ],
        ),
      ],
    );
  }
}
