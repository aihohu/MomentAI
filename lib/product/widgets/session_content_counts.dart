import 'package:flutter/material.dart';

import '../../domain/session/session_summary.dart';
import '../product_theme.dart';

/// The parent record row announces the localized counts together with its title.
class SessionContentCounts extends StatelessWidget {
  const SessionContentCounts({
    super.key,
    required this.session,
    this.includeTranscript = false,
  });

  final SessionSummary session;
  final bool includeTranscript;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: ProductMetrics.itemGap,
    runSpacing: ProductMetrics.compactGap,
    children: [
      if (includeTranscript && session.transcriptCount > 0)
        _Count(icon: Icons.notes_rounded, value: session.transcriptCount),
      if (session.imageCount > 0)
        _Count(icon: Icons.camera_alt_outlined, value: session.imageCount),
      if (session.thoughtCount > 0)
        _Count(icon: Icons.edit_note_rounded, value: session.thoughtCount),
      if (session.bookmarkCount > 0)
        _Count(icon: Icons.outlined_flag_rounded, value: session.bookmarkCount),
    ],
  );
}

class _Count extends StatelessWidget {
  const _Count({required this.icon, required this.value});

  final IconData icon;
  final int value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          icon,
          size: ProductMetrics.iconSmall,
          color: context.productColors.onSurfaceVariant,
        ),
        const SizedBox(width: ProductMetrics.compactGap),
        Text(
          '$value',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w400,
            color: context.productColors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
