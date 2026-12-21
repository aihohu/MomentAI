import '../core/ai/ai_models.dart';
import '../l10n/app_localization.dart';
import 'product_formatters.dart';

String aiRunLabel(AiRun run) {
  final status = switch (run.status) {
    AiRunStatus.running => l10n.generating,
    AiRunStatus.complete => l10n.completed,
    AiRunStatus.failed => l10n.failed,
    AiRunStatus.interrupted => l10n.interrupted428,
  };
  return '${run.model} · $status';
}

String _clockTime(DateTime local) =>
    '${local.hour.toString().padLeft(2, '0')}:'
    '${local.minute.toString().padLeft(2, '0')}';

String formatConversationTime(DateTime value) {
  final local = value.toLocal();
  final now = DateTime.now();
  final difference = now.difference(local);
  if (!difference.isNegative && difference.inMinutes < 1) return l10n.justNow;
  if (!difference.isNegative && difference.inMinutes < 60) {
    return l10n.minAgo(difference.inMinutes.toString());
  }
  if (_sameDay(local, now)) {
    return _clockTime(local);
  }
  final yesterday = now.subtract(const Duration(days: 1));
  if (_sameDay(local, yesterday)) return l10n.yesterday;
  return formatSessionDate(local);
}

String formatChatDate(DateTime value) {
  final local = value.toLocal();
  final now = DateTime.now();
  final time = _clockTime(local);
  if (_sameDay(local, now)) return l10n.today(time);
  final yesterday = now.subtract(const Duration(days: 1));
  if (_sameDay(local, yesterday)) return l10n.yesterday434(time);
  return formatSessionDate(local);
}

bool _sameDay(DateTime left, DateTime right) =>
    left.year == right.year &&
    left.month == right.month &&
    left.day == right.day;
