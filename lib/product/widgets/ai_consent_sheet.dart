import 'package:flutter/material.dart';

import '../../core/ai/ai_request.dart';
import '../../l10n/app_localization.dart';
import '../product_theme.dart';

class AiConsentSheet extends StatelessWidget {
  const AiConsentSheet({super.key, required this.request});
  final AiPreparedRequest request;

  static Future<bool> confirm(
    BuildContext context,
    AiPreparedRequest request,
  ) async =>
      await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => AiConsentSheet(request: request),
      ) ==
      true;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final config = request.configuration;
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.all(10),
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
        height: MediaQuery.sizeOf(context).height * 0.68,
        decoration: BoxDecoration(
          color: context.productColors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: context.productColors.primaryContainer,
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Icon(
                          Icons.verified_user_outlined,
                          color: context.productColors.primary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      l10n.useYourModelService,
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      l10n.aiFeaturesSendTheCurrentRecordingS,
                      style: TextStyle(
                        color: context.productColors.onSurfaceVariant,
                        height: 1.6,
                      ),
                    ),
                    const SizedBox(height: 15),
                    Container(
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: context.productColors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        children: [
                          _ConsentFact(
                            l10n.onlyThisRecordingSTextSpeakerLabels,
                          ),
                          SizedBox(height: 9),
                          _ConsentFact(l10n.audioImagesNotesAndApiKeysAre),
                          SizedBox(height: 9),
                          _ConsentFact(l10n.shownOnceBeforeFirstUsingAi),
                        ],
                      ),
                    ),
                    const SizedBox(height: 13),
                    Text(
                      '${config.modelName}  ·  ${config.endpoint}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.productColors.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const Key('ai-confirm-send'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.agreeAndContinue),
            ),
            const SizedBox(height: 4),
            TextButton(
              key: const Key('ai-cancel-consent'),
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.notNow),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConsentFact extends StatelessWidget {
  const _ConsentFact(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(Icons.check_rounded, size: 16, color: context.productColors.primary),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            color: context.productColors.onSurfaceVariant,
            fontSize: 12,
            height: 1.45,
          ),
        ),
      ),
    ],
  );
}
