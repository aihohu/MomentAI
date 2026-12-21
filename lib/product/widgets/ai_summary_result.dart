import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../l10n/app_localization.dart';
import '../ai_formatters.dart';
import '../product_theme.dart';
import '../recording_summary_text.dart';
import 'ai_markdown_view.dart';

class AiSummaryResult extends StatelessWidget {
  const AiSummaryResult({
    super.key,
    required this.run,
    required this.sourceChanged,
  });

  final AiRun run;
  final bool sourceChanged;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final document = RecordingSummaryText.tryParse(run.text);
    if (document == null || run.status != AiRunStatus.complete) {
      return _UnstructuredSummary(run: run, sourceChanged: sourceChanged);
    }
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
