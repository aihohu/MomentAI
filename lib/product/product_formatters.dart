import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../core/asr/bailian_settings.dart';
import '../domain/session/session_summary.dart';

String formatDuration(int milliseconds) {
  final totalSeconds = (milliseconds / 1000).floor().clamp(0, 359999);
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(hours)}:${two(minutes)}:${two(seconds)}';
}

String transcriptionGapLabel(
  int startSample,
  int endSample, {
  bool rangeOnly = false,
}) {
  final startMs = startSample ~/ 16;
  final endMs = (endSample + 15) ~/ 16;
  final subsecond = startMs ~/ 1000 == endMs ~/ 1000;
  String timestamp(int ms) => subsecond
      ? '${formatDuration(ms)}.${(ms % 1000).toString().padLeft(3, '0')}'
      : formatDuration(ms);
  if (rangeOnly) return '${timestamp(startMs)} – ${timestamp(endMs)}';
  return l10n.speechGap(timestamp(startMs), timestamp(endMs));
}

String recordConfirmationDetails(SessionSummary r) =>
    '${formatSessionDate(r.startedAt, includeYear: true)} · ${formatDuration(r.durationMs)}';

String formatSessionDate(
  DateTime date, {
  bool includeYear = false,
  AppLocalizations? strings,
}) {
  final locale = (strings ?? l10n).localeName;
  initializeDateFormatting(locale);
  if (includeYear) {
    return DateFormat.yMd(locale).add_Hm().format(date.toLocal());
  }
  final pattern = locale == 'zh' ? 'M月d日 HH:mm' : 'MMM d, HH:mm';
  return DateFormat(pattern, locale).format(date.toLocal());
}

String homeDayLabel(DateTime day, DateTime now) {
  final local = day.toLocal();
  final today = now.toLocal();
  initializeDateFormatting(l10n.localeName);
  final date = DateTime(local.year, local.month, local.day);
  if (date == DateTime(today.year, today.month, today.day)) {
    return l10n.homeToday;
  }
  if (date == DateTime(today.year, today.month, today.day - 1)) {
    return l10n.yesterday;
  }
  if (date.year != today.year) {
    return DateFormat.yMMMd(l10n.localeName).format(date);
  }
  return DateFormat.MMMd(l10n.localeName).format(date);
}

String sessionSourceLabel(SessionSummary session) {
  if (session.importedFromSessionId.isNotEmpty) return l10n.homeArchiveOrigin;
  return session.isAudioImport
      ? l10n.homeImportedAudio
      : l10n.homeLocalRecording;
}

String sessionDateLabel(SessionSummary session) =>
    session.isAudioImport && session.importedFromSessionId.isEmpty
    ? l10n.audioImportDate(formatSessionDate(session.startedAt))
    : formatSessionDate(session.startedAt);

String defaultSessionTitle(DateTime date, {AppLocalizations? strings}) =>
    (strings ?? l10n).recordingAtDate(
      formatSessionDate(date, strings: strings),
    );

bool isDefaultSessionTitle(String title, DateTime startedAt) =>
    AppLocalizations.supportedLocales.any(
      (locale) =>
          title ==
          defaultSessionTitle(
            startedAt,
            strings: lookupAppLocalizations(locale),
          ),
    );

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  final decimals = value >= 10 || unit == 0 ? 0 : 1;
  return '${value.toStringAsFixed(decimals)} ${units[unit]}';
}

String sessionStatusLabel(SessionStatus status) => switch (status) {
  SessionStatus.authorizing => l10n.waitingForPermission,
  SessionStatus.preparing => l10n.starting,
  SessionStatus.recording => l10n.recording,
  SessionStatus.pausing => l10n.pausing,
  SessionStatus.paused => l10n.paused,
  SessionStatus.resuming => l10n.resuming,
  SessionStatus.interrupted => l10n.interrupted,
  SessionStatus.finalizing => l10n.finishingSafely,
  SessionStatus.completed => l10n.complete,
  SessionStatus.completedWithGaps => l10n.hasGaps,
  SessionStatus.recovering => l10n.recovering,
  SessionStatus.failed => l10n.needsAttention,
  SessionStatus.unknown => l10n.unknownStatus,
};

String? localizedTextLayer(String? value) => switch (value) {
  '精修文字（部分回退实时原文）' => l10n.refinedTextWithSomeOriginalSegments,
  '精修文字' => l10n.refinedText,
  '实时原文' => l10n.originalTranscript,
  _ => value,
};

String bailianAddressLabel(BailianEndpointInfo info, AppLocalizations s) {
  final region = info.region == BailianRegion.beijing
      ? s.bailianBeijing
      : s.bailianSingapore;
  final workspace = info.workspaceId;
  return '$region · ${workspace == null ? s.bailianSharedAddress : s.bailianWorkspace(workspace)}';
}

/// Friendly labels are presentation only. Keep aliases, profile IDs and
/// provider model IDs untouched when switching languages or connections.
String bailianModelLabel(String id, AppLocalizations s, {String alias = ''}) {
  if (alias.isNotEmpty) return alias;
  return switch (id) {
    bailianModel => s.liveGeneral,
    bailianParaformerModel => s.liveMixed,
    _ => id,
  };
}

String bailianLanguageLabel(BailianLanguage language, AppLocalizations s) =>
    switch (language) {
      BailianLanguage.auto => s.speechLanguageAuto,
      BailianLanguage.zh => s.speechLanguageZh,
      BailianLanguage.en => s.speechLanguageEn,
      BailianLanguage.ja => s.speechLanguageJa,
      BailianLanguage.yue => s.speechLanguageYue,
      BailianLanguage.ko => s.speechLanguageKo,
      BailianLanguage.de => s.speechLanguageDe,
      BailianLanguage.fr => s.speechLanguageFr,
      BailianLanguage.ru => s.speechLanguageRu,
    };

String bailianTargetLabel(BailianConnection target, AppLocalizations s) {
  final model = bailianModelLabel(target.modelId, s, alias: target.alias);
  return target.modelId == bailianParaformerModel
      ? '$model · ${bailianLanguageLabel(target.language, s)}'
      : model;
}

String bailianModelHint(String id, AppLocalizations s) => switch (id) {
  bailianModel => s.liveGeneralHint,
  bailianParaformerModel => s.liveMixedHint,
  _ => id,
};
