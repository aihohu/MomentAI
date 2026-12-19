import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../domain/session/session_summary.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import 'session_content_counts.dart';

class SessionSummaryCard extends StatelessWidget {
  const SessionSummaryCard({super.key, required this.session, this.onTap});

  final SessionSummary session;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Semantics(
      container: true,
      button: onTap != null,
      enabled: onTap != null,
      onTap: onTap,
      label: _semanticLabel(),
      child: ExcludeSemantics(
        child: Card(
          key: ValueKey('product-session-${session.sessionId}'),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          session.title.isEmpty
                              ? l10n.untitledRecording
                              : session.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 12),
                      _StatusBadge(status: session.status),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${sessionDateLabel(session)}  ·  ${formatDuration(session.durationMs)}',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: context.productColors.onSurfaceVariant,
                    ),
                  ),
                  if (session.anchorCount > 0 ||
                      session.transcriptCount > 0) ...[
                    const SizedBox(height: 12),
                    SessionContentCounts(
                      session: session,
                      includeTranscript: true,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _semanticLabel() {
    final parts = <String>[
      session.title.isEmpty ? l10n.untitledRecording : session.title,
      sessionStatusLabel(session.status),
      sessionDateLabel(session),
      l10n.duration856((formatDuration(session.durationMs)).toString()),
      if (session.transcriptCount > 0)
        l10n.transcriptEntries((session.transcriptCount).toString()),
      if (session.imageCount > 0)
        l10n.photos858((session.imageCount).toString()),
      if (session.thoughtCount > 0)
        l10n.notes((session.thoughtCount).toString()),
      if (session.bookmarkCount > 0)
        l10n.highlights((session.bookmarkCount).toString()),
    ];
    return parts.join('，');
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.status});

  final SessionStatus status;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final warning =
        status == SessionStatus.completedWithGaps ||
        status == SessionStatus.interrupted ||
        status == SessionStatus.failed ||
        status == SessionStatus.unknown;
    final active = status.isActive && !warning;
    final background = warning
        ? context.productColors.tertiaryContainer
        : active
        ? context.productColors.errorContainer
        : context.productColors.primaryContainer;
    final foreground = warning
        ? context.productColors.tertiary
        : active
        ? context.productColors.error
        : context.productColors.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        sessionStatusLabel(status),
        style: TextStyle(
          color: foreground,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
