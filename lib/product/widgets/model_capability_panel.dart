import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../l10n/app_localization.dart';

String capabilityLabel(AiModelCapabilities? caps, AppLocalizations s) =>
    switch (caps?.task) {
      null => s.capUnknown,
      AiModelTask.chat when caps!.inputs.length > 2 => s.capMultimodal,
      AiModelTask.chat when caps!.inputs.contains(AiModality.image) =>
        s.capVision,
      AiModelTask.chat when caps!.inputs.length > 1 => s.capMultimodal,
      AiModelTask.chat => s.capChat,
      AiModelTask.imageGeneration => s.capImageGeneration,
      AiModelTask.liveSpeech => s.svcRealtime,
      AiModelTask.fileSpeech => s.svcFile,
      AiModelTask.speechGeneration => s.capSpeechGeneration,
      AiModelTask.embedding => s.capEmbedding,
    };

class ModelCapabilityPanel extends StatelessWidget {
  const ModelCapabilityPanel(this.capabilities, {super.key});
  final AiModelCapabilities? capabilities;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, theme = Theme.of(context), caps = capabilities;
    final label = capabilityLabel(caps, s);
    final hint = switch (caps?.task) {
      null => s.capUnknownHint,
      AiModelTask.chat => s.capTextUse,
      AiModelTask.liveSpeech => s.capLiveUse,
      _ => s.capCatalogUse,
    };
    Widget direction(String title, Set<AiModality> modes) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 10,
          runSpacing: 4,
          children: [
            if (modes.isEmpty) Text(s.capUnspecified),
            for (final m in AiModality.values.where(modes.contains))
              Builder(
                builder: (context) {
                  final (icon, name) = switch (m) {
                    AiModality.text => (Icons.text_fields, s.capText),
                    AiModality.image => (Icons.image_outlined, s.capImage),
                    AiModality.video => (Icons.videocam_outlined, s.capVideo),
                    AiModality.audio => (Icons.graphic_eq, s.capAudio),
                    AiModality.vector => (Icons.grain, s.capVector),
                  };
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 16),
                      const SizedBox(width: 4),
                      Flexible(child: Text(name)),
                    ],
                  );
                },
              ),
          ],
        ),
      ],
    );
    return Container(
      key: const Key('model-capability-panel'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.titleSmall),
          if (caps != null) ...[
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, box) {
                final input = direction(s.capInput, caps.inputs),
                    output = direction(s.capOutput, caps.outputs);
                if (box.maxWidth < 300 ||
                    MediaQuery.textScalerOf(context).scale(14) > 18) {
                  return Column(
                    key: const Key('cap-stacked'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [input, const SizedBox(height: 10), output],
                  );
                }
                return Row(
                  key: const Key('cap-columns'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: input),
                    const SizedBox(width: 12),
                    Expanded(child: output),
                  ],
                );
              },
            ),
          ],
          const SizedBox(height: 8),
          Text(
            hint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
