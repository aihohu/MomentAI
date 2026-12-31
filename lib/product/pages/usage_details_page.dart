import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_presets.dart';
import '../../core/ai/ai_session_engine.dart';
import '../../core/asr/speech_usage.dart';
import '../../core/session/session_repository.dart';
import '../../l10n/app_localization.dart';
import '../ai_services.dart';
import '../product_theme.dart';
import '../widgets/settings_navigation_row.dart';

class UsageDetailsPage extends StatefulWidget {
  const UsageDetailsPage({
    super.key,
    required this.services,
    required this.sessions,
  });

  final AiServices services;
  final SessionRepository sessions;

  @override
  State<UsageDetailsPage> createState() => _UsageDetailsPageState();
}

// Retain only the fields this page renders. Request messages and answers stay
// in their original documents and are never copied into a second history.
class _TextAttempt {
  _TextAttempt(AiRun run)
    : id = run.id,
      kind = run.kind,
      status =
          run.status == AiRunStatus.running &&
              !AiSessionEngine.isGenerating(run.id)
          ? AiRunStatus.interrupted
          : run.status,
      createdAt = run.createdAt,
      provider = aiPreset(inferAiPreset(run.endpoint)),
      host = Uri.tryParse(run.endpoint)?.host ?? '',
      model = run.model,
      tokens = run.totalTokens;
  final String id, host, model;
  final AiRunKind kind;
  final AiRunStatus status;
  final AiProviderPreset provider;
  final DateTime createdAt;
  final int? tokens;

  String get providerName {
    if (provider.custom && host.isNotEmpty) return host;
    return l10n.localeName.startsWith('zh') ? provider.nameZh : provider.nameEn;
  }
}

class _UsageSnapshot {
  final attempts = <String, _TextAttempt>{};
  final speech = <String, SpeechUsage>{};
  bool partial = false;
  bool hasRecordings = false;

  void include(AiDocument document) {
    for (final run in document.runs) {
      final previous = attempts[run.id];
      if (previous != null &&
          previous.tokens != null &&
          run.totalTokens == null) {
        continue;
      }
      attempts[run.id] = _TextAttempt(run);
    }
  }
}

class _UsageDetailsPageState extends State<UsageDetailsPage> {
  late Future<_UsageSnapshot> _usage = _read();
  late final StreamSubscription<void> _activity;

  @override
  void initState() {
    super.initState();
    _activity = AiSessionEngine.activityChanges.listen((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    unawaited(_activity.cancel());
    super.dispose();
  }

  Future<_UsageSnapshot> _read() async {
    final result = _UsageSnapshot();
    final services = widget.services;
    try {
      result.include(
        await services.openChatDocumentStore().read(aiChatWorkspaceId),
      );
    } catch (_) {
      result.partial = true;
    }
    if (!mounted) return result;
    try {
      for (final session in await widget.sessions.listSessions()) {
        if (!mounted) break;
        result.hasRecordings = true;
        try {
          await for (final attempt
              in services.readSpeechUsage(session.directory).handleError((
                Object _,
              ) {
                result.partial = true;
              })) {
            result.speech[attempt.id] = attempt;
          }
        } catch (_) {
          result.partial = true;
        }
        try {
          result.include(
            await services
                .documentStore(session.directory)
                .read(session.sessionId),
          );
        } catch (_) {
          result.partial = true;
        }
      }
    } catch (_) {
      result.partial = true;
    }
    return result;
  }

  Future<void> _refresh() async {
    final pending = _read();
    setState(() {
      _usage = pending;
    });
    await pending;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return Scaffold(
      appBar: settingsAppBar(context, s.usageDetails),
      body: SettingsBody(
        child: FutureBuilder<_UsageSnapshot>(
          future: _usage,
          builder: (context, snapshot) {
            final data = snapshot.data;
            if (data == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final groups = <String, List<_TextAttempt>>{};
            final attempts = data.attempts.values.toList()
              ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
            for (final item in attempts) {
              groups.putIfAbsent(item.providerName, () => []).add(item);
            }
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.all(16),
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ProductMetrics.itemGap,
                    ),
                    child: Text(
                      s.usageScope,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: context.productColors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (data.partial)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(s.usagePartial),
                      trailing: TextButton(
                        onPressed: _refresh,
                        child: Text(s.retry),
                      ),
                    ),
                  const SizedBox(height: ProductMetrics.groupGap),
                  if (groups.isEmpty && data.speech.isEmpty && !data.partial)
                    _NoUsage(s.usageNoRequests)
                  else ...[
                    SettingsGroup(
                      title: s.usageText,
                      children: [
                        if (groups.isEmpty && !data.partial)
                          _NoUsage(s.usageNoRequests),
                        for (final group in groups.entries)
                          _ProviderUsage(
                            name: group.key,
                            attempts: group.value,
                          ),
                      ],
                    ),
                    const SizedBox(height: ProductMetrics.groupGap),
                    SettingsGroup(
                      title: s.usageSpeech,
                      children: [
                        if (data.speech.isNotEmpty)
                          _SpeechUsageGroup(
                            attempts: data.speech.values.toList()
                              ..sort(
                                (a, b) => b.startedAt.compareTo(a.startedAt),
                              ),
                          ),
                        if (data.speech.isEmpty && !data.partial)
                          _NoUsage(
                            data.hasRecordings
                                ? s.usageNoSpeechReceipts
                                : s.usageNoRequests,
                          ),
                      ],
                    ),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Text(
                      s.usageSpeechHistoryHint,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: context.productColors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _NoUsage extends StatelessWidget {
  const _NoUsage(this.message);
  final String message;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(ProductMetrics.gutter),
    child: Text(
      message,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: context.productColors.onSurfaceVariant,
      ),
    ),
  );
}

class _UsageFact extends StatelessWidget {
  const _UsageFact(this.label, this.value);
  final String label, value;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label · $value',
    excludeSemantics: true,
    child: LayoutBuilder(
      builder: (context, bounds) {
        final narrow =
            bounds.maxWidth < 340 ||
            MediaQuery.textScalerOf(context).scale(14) > 17;
        final title = Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: context.productColors.onSurfaceVariant,
          ),
        );
        final number = Text(
          value,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            color: context.productColors.onSurface,
          ),
        );
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, number],
          );
        }
        return Row(
          children: [
            Expanded(child: title),
            const SizedBox(width: 8),
            Flexible(child: number),
          ],
        );
      },
    ),
  );
}

class _AttemptTime extends StatelessWidget {
  const _AttemptTime(this.time);
  final DateTime time;
  @override
  Widget build(BuildContext context) {
    final material = MaterialLocalizations.of(context);
    final local = time.toLocal();
    return Wrap(
      spacing: 8,
      children: [
        Text(material.formatShortDate(local)),
        Text(material.formatTimeOfDay(TimeOfDay.fromDateTime(local))),
      ],
    );
  }
}

class _ProviderUsage extends StatelessWidget {
  const _ProviderUsage({required this.name, required this.attempts});
  final String name;
  final List<_TextAttempt> attempts;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final counts = attempts.map((r) => r.tokens).whereType<int>().toList();
    final missing = attempts.length - counts.length;
    final reported = counts.isEmpty
        ? s.usageUnknown
        : counts.fold<int>(0, (sum, count) => sum + count).toString();
    return ExpansionTile(
      tilePadding: const EdgeInsets.symmetric(
        horizontal: ProductMetrics.gutter,
        vertical: ProductMetrics.compactGap,
      ),
      collapsedShape: const Border(),
      shape: const Border(),
      childrenPadding: const EdgeInsets.only(bottom: ProductMetrics.inlineGap),
      backgroundColor: context.productColors.surfaceContainerLow,
      key: PageStorageKey('usage-$name'),
      title: Text(name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: ProductMetrics.compactGap),
          _UsageFact(s.usageRequests, '${attempts.length}'),
          _UsageFact(s.usageTokens, reported),
          if (missing > 0) _UsageFact(s.usageMissing, '$missing'),
        ],
      ),
      children: [
        for (final run in attempts) ...[
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            minVerticalPadding: ProductMetrics.itemGap,
            key: ValueKey('usage-attempt-${run.id}'),
            title: Text(
              '${run.kind == AiRunKind.chat ? s.settingsAskAi : s.aiSummary} · ${run.model}',
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: ProductMetrics.compactGap),
                Wrap(
                  spacing: ProductMetrics.inlineGap,
                  children: [
                    _AttemptTime(run.createdAt),
                    Text(switch (run.status) {
                      AiRunStatus.running => s.generating,
                      AiRunStatus.interrupted => s.interrupted,
                      AiRunStatus.complete => s.completed,
                      AiRunStatus.failed => s.failed,
                    }),
                  ],
                ),
                _UsageFact(s.usageTokens, '${run.tokens ?? s.usageUnknown}'),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _SpeechUsageGroup extends StatelessWidget {
  const _SpeechUsageGroup({required this.attempts});
  final List<SpeechUsage> attempts;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final seconds = NumberFormat('0.###', s.localeName);
    final sent = attempts.fold<int>(0, (sum, item) => sum + item.sentSamples);
    final durations = attempts
        .map((r) => r.reportedSeconds)
        .whereType<int>()
        .toList();
    final missing = attempts.length - durations.length;
    String sentLabel(int samples) => '${seconds.format(samples / 16000)} s';
    String reportLabel(int? value) =>
        value == null ? s.usageUnknown : '${seconds.format(value)} s';
    return ExpansionTile(
      tilePadding: const EdgeInsets.symmetric(
        horizontal: ProductMetrics.gutter,
        vertical: ProductMetrics.compactGap,
      ),
      collapsedShape: const Border(),
      shape: const Border(),
      childrenPadding: const EdgeInsets.only(bottom: ProductMetrics.inlineGap),
      backgroundColor: context.productColors.surfaceContainerLow,
      key: const PageStorageKey('speech-usage-details'),
      title: Text(s.bailianSpeech),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: ProductMetrics.compactGap),
          _UsageFact(s.usageRequests, '${attempts.length}'),
          _UsageFact(s.usageAudioSent, sentLabel(sent)),
          _UsageFact(
            s.usageAudioReported,
            reportLabel(
              durations.isEmpty ? null : durations.reduce((a, b) => a + b),
            ),
          ),
          if (missing > 0) _UsageFact(s.usageMissing, '$missing'),
        ],
      ),
      children: [
        for (final entry in attempts) ...[
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            minVerticalPadding: ProductMetrics.itemGap,
            key: ValueKey('usage-speech-${entry.id}'),
            title: _AttemptTime(entry.startedAt),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(switch (entry.status) {
                  SpeechAttemptStatus.running => s.usageUnknown,
                  SpeechAttemptStatus.complete => s.completed,
                  SpeechAttemptStatus.failed => s.failed,
                }),
                _UsageFact(s.usageAudioSent, sentLabel(entry.sentSamples)),
                _UsageFact(
                  s.usageAudioReported,
                  reportLabel(entry.reportedSeconds),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
