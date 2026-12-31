import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../l10n/app_localization.dart';
import '../ai_formatters.dart';
import '../product_theme.dart';
import 'ai_markdown_view.dart';

class AiChatTurn extends StatelessWidget {
  const AiChatTurn({
    super.key,
    required this.run,
    required this.onRetry,
    this.repeatedChange = false,
    this.sourceChanged = false,
    this.onSwitchModel,
    this.sources,
  });
  final Widget? sources;
  final bool sourceChanged;
  final bool repeatedChange;
  final AiRun run;
  final VoidCallback? onRetry;
  final VoidCallback? onSwitchModel;

  // Older persisted errors contain the localized message, not a provider code.
  static final _regionErrors = {
    for (final locale in AppLocalizations.supportedLocales)
      lookupAppLocalizations(locale).serviceReportedRegionUnavailable,
  };

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Padding(
      padding: const EdgeInsets.only(bottom: ProductMetrics.groupGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 310),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: context.productColors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(ProductMetrics.groupRadius),
              ),
              child: SelectableText(
                run.question,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
          ),
          const SizedBox(height: ProductMetrics.gutter),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (sourceChanged) ...[
                Text(
                  repeatedChange
                      ? l10n.previousTranscriptAnswer
                      : l10n.theRecordingTextOrSpeakersHaveChanged423,
                  style: TextStyle(
                    color: context.productColors.tertiary,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 4),
              ],
              if (run.status != AiRunStatus.complete)
                Text(
                  aiRunLabel(run),
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              if (run.text.isNotEmpty) ...[
                if (run.status != AiRunStatus.complete)
                  const SizedBox(height: 8),
                AiMarkdownView(data: run.text),
                ?sources,
              ],
              if (run.error != null) ...[
                const SizedBox(height: 8),
                Text(
                  run.error!,
                  style: TextStyle(color: context.productColors.error),
                ),
                if (_regionErrors.contains(run.error))
                  TextButton(
                    onPressed: onSwitchModel,
                    child: Text(l10n.switchModel),
                  )
                else if (onRetry != null)
                  TextButton(onPressed: onRetry, child: Text(l10n.sendAgain)),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
