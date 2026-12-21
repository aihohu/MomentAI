import 'dart:async';

import 'package:flutter/material.dart';

import '../core/asr/stage1_transcription_controller.dart';
import '../core/playback/stage1_playback_controller.dart';
import '../features/timeline/stage1_timeline_card.dart';
import '../l10n/app_localization.dart';
import 'poc_bridge.dart';

/// Debug-only recording console. Technical diagnostics stay in English.
class PoCPage extends StatefulWidget {
  const PoCPage({
    super.key,
    required this.bridge,
    this.transcriptionController,
    this.playbackController,
  });
  final PoCBridge bridge;
  final Stage1TranscriptionController? transcriptionController;
  final Stage1PlaybackController? playbackController;

  @override
  State<PoCPage> createState() => _PoCPageState();
}

class _PoCPageState extends State<PoCPage> with WidgetsBindingObserver {
  static const _maximumThoughtCharacters = 4000;

  PoCSnapshot snapshot = PoCSnapshot.idle();
  List<RecoveryCandidate> recoveryCandidates = const [];
  StreamSubscription<PoCSnapshot>? subscription;
  final Map<String, RecoveryVerification> recoveredSessions = {};
  String? message;
  bool busy = false;
  Map<Object?, Object?> compatibility = const {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.transcriptionController?.addListener(_transcriptionChanged);
    subscription = widget.bridge.events.listen((value) {
      if (!mounted) return;
      setState(() {
        snapshot = value;
        final nextMessage = value.error == null
            ? eventCopy(value.event)
            : l10n.operationFailedTryAgain;
        if (nextMessage != null) message = nextMessage;
      });
    }, onError: (Object _) => setMessage(l10n.operationFailedTryAgain));
    unawaited(refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.transcriptionController?.removeListener(_transcriptionChanged);
    unawaited(subscription?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void> refresh() async {
    try {
      final next = await widget.bridge.snapshot();
      final candidates = await widget.bridge.scanRecovery();
      final nextCompatibility = await widget.bridge.compatibilityReport();
      if (!mounted) return;
      setState(() {
        snapshot = next;
        recoveryCandidates = candidates;
        compatibility = nextCompatibility;
      });
    } catch (_) {
      setMessage(l10n.operationFailedTryAgain);
    }
  }

  Future<void> runAction(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await action();
    } catch (_) {
      setMessage(l10n.operationFailedTryAgain);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void setMessage(String value) {
    if (mounted) setState(() => message = value);
  }

  void _transcriptionChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final recording = snapshot.isRecording;
    final activeCapture = snapshot.isActiveCapture;
    final transitioning = snapshot.isTransitioning;
    final canToggle = !busy && (snapshot.canStart || snapshot.canStop);
    final toggleLabel = switch (snapshot.state) {
      'authorizing' => context.strings.waitingForPermission,
      'preparing' => context.strings.starting,
      'pausing' => context.strings.pausing,
      'paused' => context.strings.finishAndSave,
      'resuming' => context.strings.resumingRecording,
      'finalizing' => context.strings.finishingSafely464,
      'interrupted' => context.strings.finishAndSave,
      _ when recording => context.strings.captureEndLabel,
      _ => context.strings.startRecording,
    };
    return Scaffold(
      appBar: AppBar(
        title: const Text('MomentAI · Capture Alpha'),
        actions: [
          IconButton(
            onPressed: busy ? null : refresh,
            tooltip: MaterialLocalizations.of(
              context,
            ).refreshIndicatorSemanticLabel,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            const IntroCard(),
            if (widget.transcriptionController != null) ...[
              const SizedBox(height: 12),
              Stage1TimelineCard(
                exporter: widget.bridge,
                controller: widget.transcriptionController!,
                playbackController: widget.playbackController,
                playbackEnabled: !activeCapture && !transitioning,
              ),
            ],
            const SizedBox(height: 12),
            RuntimeCard(snapshot: snapshot),
            if (message != null) ...[
              const SizedBox(height: 10),
              MaterialBanner(
                content: Text(message!),
                leading: const Icon(Icons.info_outline),
                actions: [
                  TextButton(
                    onPressed: () => setState(() => message = null),
                    child: Text(context.strings.close),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 18),
            Text(
              'Background capture',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const Key('record-toggle'),
              onPressed: !canToggle
                  ? null
                  : () => runAction(() async {
                      snapshot = snapshot.canStop
                          ? await widget.bridge.stop()
                          : await widget.bridge.start();
                      if (mounted) setState(() {});
                    }),
              icon: transitioning
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      snapshot.canStop ? Icons.stop_circle_outlined : Icons.mic,
                    ),
              label: Text(toggleLabel),
            ),
            const SizedBox(height: 8),
            Text(
              activeCapture
                  ? 'Lock the screen or switch apps for a minute. Check that audio time and chunk count increase.'
                  : 'Check for at least 512 MB free. Audio is stored in the app directory.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              key: const Key('recording-pause-toggle'),
              onPressed: busy || (!snapshot.canPause && !snapshot.canResume)
                  ? null
                  : () => runAction(() async {
                      snapshot = snapshot.canResume
                          ? await widget.bridge.resumeRecording()
                          : await widget.bridge.pauseRecording();
                      if (mounted) setState(() {});
                    }),
              icon: Icon(
                snapshot.canResume ? Icons.mic_rounded : Icons.pause_rounded,
              ),
              label: Text(
                snapshot.canResume
                    ? context.strings.resumeRecording
                    : context.strings.pauseRecording,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'Audio interruption recovery',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              key: const Key('inject-audio-interruption'),
              onPressed: snapshot.state != 'recording' || busy
                  ? null
                  : () => runAction(() async {
                      await widget.bridge.injectAudioInterruptionForTest();
                      message =
                          'Injected a 3 s interruption. Check the engine state and committed audio.';
                      if (mounted) setState(() {});
                    }),
              icon: const Icon(Icons.pause_circle_outline),
              label: const Text('Interrupt audio for 3 s and resume'),
            ),
            const SizedBox(height: 8),
            Text(
              'This restarts the recording engine. Test calls and Siri separately on a device.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            S15AcceptanceCard(
              snapshot: snapshot,
              compatibility: compatibility,
              busy: busy,
              onRunInterruptions: snapshot.state != 'recording' || busy
                  ? null
                  : () => runAction(() async {
                      final result = await widget.bridge
                          .runInterruptionStressTest();
                      snapshot = await widget.bridge.snapshot();
                      message =
                          'Interruptions ${result['completed_count']}/${result['target_count']} · '
                          'max restart attempts ${result['maximum_restart_attempts']}. Record for 10 more seconds before stopping.';
                      if (mounted) setState(() {});
                    }),
              onInjectLowStorage: snapshot.state != 'recording' || busy
                  ? null
                  : confirmLowStorage,
              onRefreshCompatibility: busy
                  ? null
                  : () => runAction(() async {
                      compatibility = await widget.bridge.compatibilityReport();
                      if (mounted) setState(() {});
                    }),
            ),
            const SizedBox(height: 20),
            Text(
              'ASR fault injection',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'normal', label: Text('Normal')),
                ButtonSegment(value: 'slow', label: Text('Slow')),
                ButtonSegment(value: 'failed', label: Text('Fail')),
                ButtonSegment(value: 'disabled', label: Text('Off')),
              ],
              selected: {snapshot.asrMode},
              onSelectionChanged: !recording || busy
                  ? null
                  : (value) => runAction(() async {
                      await widget.bridge.setASRMode(value.first);
                      snapshot = await widget.bridge.snapshot();
                      if (mounted) setState(() {});
                    }),
            ),
            const SizedBox(height: 8),
            Text(
              'Slow mode fills the four-slot ASR queue and drops frames. Committed audio and chunk count must keep growing.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 20),
            Text(
              'Atomic image and bookmark anchors',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('capture-image'),
              onPressed: !recording || busy
                  ? null
                  : () => runAction(() async {
                      final before = snapshot.committedMs;
                      final result = await widget.bridge.openCamera();
                      await Future<void>.delayed(
                        const Duration(milliseconds: 1200),
                      );
                      snapshot = await widget.bridge.snapshot();
                      await widget.transcriptionController?.refreshTimeline(
                        snapshot.directory,
                      );
                      message =
                          'Photos ${result['photoCount']} · anchors ${result['firstMediaMs']}–${result['lastMediaMs']} ms · '
                          'committed audio +${snapshot.committedMs - before} ms.';
                      if (mounted) setState(() {});
                    }),
              icon: const Icon(Icons.camera_alt_outlined),
              label: Text(context.strings.openCamera),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('capture-bookmark'),
              onPressed: !recording || busy
                  ? null
                  : () => runAction(() async {
                      final result = await widget.bridge.addBookmark();
                      await widget.transcriptionController?.refreshTimeline(
                        snapshot.directory,
                      );
                      message = 'Bookmark committed at ${result['atMs']} ms.';
                      if (mounted) setState(() {});
                    }),
              icon: const Icon(Icons.bookmark_add_outlined),
              label: Text(context.strings.highlight),
            ),
            const SizedBox(height: 8),
            Text(
              'Up to 10 photos per run. Photos and bookmarks use the audio sample offset. Images commit only after the file is saved.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 20),
            Text(
              'Atomic note anchors',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('capture-thought'),
              onPressed: !recording || busy
                  ? null
                  : () => unawaited(captureTextThought()),
              icon: const Icon(Icons.edit_note_outlined),
              label: Text(context.strings.writeANote),
            ),
            const SizedBox(height: 8),
            Text(
              'Saving flushes pending audio, then commits text and sample offset together. Empty or cancelled notes create no event.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 20),
            Text(
              'Crash recovery',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: !recording || busy ? null : confirmTerminate,
              icon: const Icon(Icons.power_settings_new),
              label: const Text('Terminate process for recovery test'),
            ),
            const SizedBox(height: 8),
            Text(
              'Device test only. Recovery checks hashes, isolates .part files and measures RPO.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            RecoveryList(
              candidates: recoveryCandidates,
              onRecover: recoverCandidate,
            ),
            if (recoveredSessions.isNotEmpty) ...[
              const SizedBox(height: 12),
              RecoveredSessionList(
                sessions: recoveredSessions.values.toList(growable: false),
                onVerifyAgain: recoverCandidate,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> confirmTerminate() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Terminate MomentAI?'),
        content: const Text(
          'This test skips normal shutdown. Reopen the app to check recovery and RPO.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Terminate process'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await runAction(widget.bridge.terminateForRecoveryTest);
    }
  }

  Future<void> confirmLowStorage() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Simulate 64 MB free?'),
        content: const Text(
          'This flushes the remaining audio and ends the session without filling the disk or deleting files.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Simulate and stop'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await runAction(() async {
      snapshot = await widget.bridge.injectLowStorageForTest();
      message =
          'Low-storage stop complete. Check completed_with_gaps, RPO ≤ 2 s and ASR shutdown.';
      if (mounted) setState(() {});
    });
  }

  Future<void> captureTextThought() async {
    final text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) =>
          const _TextThoughtSheet(maximumCharacters: _maximumThoughtCharacters),
    );
    if (text == null || text.isEmpty || !mounted) return;

    await runAction(() async {
      final result = await widget.bridge.addThought(text);
      await widget.transcriptionController?.refreshTimeline(snapshot.directory);
      message = 'Note committed at ${result['atMs']} ms.';
      if (mounted) setState(() {});
    });
  }

  Future<void> recoverCandidate(RecoveryCandidate candidate) =>
      runAction(() async {
        final result = await widget.bridge.recover(candidate.directory);
        RecoveryTranscriptionResult? transcription;
        var transcriptionFailed = false;
        final controller = widget.transcriptionController;
        if (controller != null) {
          try {
            transcription = await controller.recoverSessionTranscription(
              sessionId: candidate.sessionId,
              directory: candidate.directory,
            );
          } catch (_) {
            transcriptionFailed = true;
          }
        }
        final attempt =
            (recoveredSessions[candidate.directory]?.attempt ?? 0) + 1;
        final verification = RecoveryVerification(
          candidate: candidate,
          attempt: attempt,
          outcome: RecoveryOutcome.fromMap(result),
          transcription: transcription,
          transcriptionFailed: transcriptionFailed,
        );
        final summary = verification.summary;
        if (!mounted) return;
        setState(() {
          recoveryCandidates = recoveryCandidates
              .where((item) => item.directory != candidate.directory)
              .toList(growable: false);
          recoveredSessions[candidate.directory] = verification;
          message = summary;
        });
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(summary),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 5),
            ),
          );
      });
}

class _TextThoughtSheet extends StatefulWidget {
  const _TextThoughtSheet({required this.maximumCharacters});

  final int maximumCharacters;

  @override
  State<_TextThoughtSheet> createState() => _TextThoughtSheetState();
}

class _TextThoughtSheetState extends State<_TextThoughtSheet> {
  final controller = TextEditingController();
  var canSubmit = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      20,
      16,
      20,
      16 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.strings.writeANote,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 6),
        const Text(
          'Commit the note at the current audio sample, separate from the transcript.',
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('thought-input'),
          controller: controller,
          autofocus: true,
          minLines: 4,
          maxLines: 8,
          maxLength: widget.maximumCharacters,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: context.strings.forExampleRevisitTheKeyDecisionDiscussed,
          ),
          onChanged: (value) {
            final next = value.trim().isNotEmpty;
            if (next != canSubmit) setState(() => canSubmit = next);
          },
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.strings.cancel),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              key: const Key('thought-submit'),
              onPressed: canSubmit
                  ? () => Navigator.pop(context, controller.text.trim())
                  : null,
              icon: const Icon(Icons.link),
              label: Text(context.strings.saveNote),
            ),
          ],
        ),
      ],
    ),
  );
}

class IntroCard extends StatelessWidget {
  const IntroCard({super.key});

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Stage 1 Capture Alpha',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 6),
          const Text(
            'Verify local capture, transcription, timeline events and media sample offsets.',
          ),
        ],
      ),
    ),
  );
}

class S15AcceptanceCard extends StatelessWidget {
  const S15AcceptanceCard({
    super.key,
    required this.snapshot,
    required this.compatibility,
    required this.busy,
    required this.onRunInterruptions,
    required this.onInjectLowStorage,
    required this.onRefreshCompatibility,
  });

  final PoCSnapshot snapshot;
  final Map<Object?, Object?> compatibility;
  final bool busy;
  final VoidCallback? onRunInterruptions;
  final VoidCallback? onInjectLowStorage;
  final VoidCallback? onRefreshCompatibility;

  @override
  Widget build(BuildContext context) {
    final targetMs = snapshot.s15TargetMs <= 0
        ? 10800000
        : snapshot.s15TargetMs;
    final progress = (snapshot.s15ElapsedMs / targetMs).clamp(0.0, 1.0);
    final stressRunning = snapshot.interruptionStressStatus == 'running';
    final hardware = compatibility['hardware_identifier']?.toString() ?? '—';
    final system = compatibility['system_version']?.toString() ?? '—';
    final appVersion = compatibility['app_version']?.toString() ?? '—';
    final appBuild = compatibility['app_build']?.toString() ?? '—';
    final storageBytes = numberValue(compatibility['available_storage_bytes']);
    final storageGiB = storageBytes <= 0
        ? '—'
        : '${(storageBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GiB';
    return Card(
      key: const Key('s1-5-acceptance-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Durability and compatibility',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: progress),
            const SizedBox(height: 6),
            Text(
              'Elapsed ${durationText(snapshot.s15ElapsedMs)} / ${durationText(targetMs)} · '
              'background entries ${snapshot.s15BackgroundCount} · '
              'locks ${snapshot.s15ProtectedDataUnavailableCount}',
            ),
            const SizedBox(height: 10),
            Text(
              '$hardware · OS $system · App $appVersion ($appBuild) · $storageGiB free',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('s1-5-compatibility-refresh'),
              onPressed: onRefreshCompatibility,
              icon: const Icon(Icons.devices_other),
              label: const Text('Refresh device report'),
            ),
            const SizedBox(height: 6),
            FilledButton.tonalIcon(
              key: const Key('s1-5-run-100-interruptions'),
              onPressed: onRunInterruptions,
              icon: stressRunning
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.repeat),
              label: Text(
                stressRunning
                    ? 'Interruptions ${snapshot.interruptionStressCompleted}/${snapshot.interruptionStressTarget}'
                    : 'Run 100 audio interruptions',
              ),
            ),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              key: const Key('s1-5-low-storage'),
              onPressed: onInjectLowStorage,
              icon: const Icon(Icons.sd_storage_outlined),
              label: const Text('Simulate low storage and stop'),
            ),
            const SizedBox(height: 8),
            Text(
              '100 interruptions take about 75 s. The low-storage test ends the current session. For endurance testing, lock the device and run the app independently.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class RuntimeCard extends StatelessWidget {
  const RuntimeCard({super.key, required this.snapshot});
  final PoCSnapshot snapshot;

  @override
  Widget build(BuildContext context) => Card(
    color: snapshot.rpoPass ? const Color(0xFFE5F1E9) : const Color(0xFFFFE9E4),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                snapshot.isUserPaused
                    ? Icons.pause_circle_outline_rounded
                    : snapshot.isActiveCapture
                    ? Icons.fiber_manual_record
                    : Icons.archive_outlined,
                color: snapshot.isUserPaused
                    ? Colors.green
                    : snapshot.isActiveCapture
                    ? Colors.red
                    : null,
              ),
              const SizedBox(width: 8),
              Text(
                snapshot.state,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              Text(
                snapshot.rpoPass ? 'RPO PASS' : 'RPO FAIL',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const Divider(height: 24),
          Wrap(
            spacing: 20,
            runSpacing: 10,
            children: [
              Metric(
                label: 'Captured',
                value: durationText(snapshot.capturedMs),
              ),
              Metric(
                label: 'Committed',
                value: durationText(snapshot.committedMs),
              ),
              Metric(label: 'RPO', value: '${snapshot.rpoMs} ms'),
              Metric(label: 'Chunk', value: '${snapshot.chunkCount}'),
              Metric(label: 'ASR queue', value: '${snapshot.asrQueueDepth}/4'),
              Metric(
                label: 'ASR drops',
                value: '${snapshot.asrDroppedBuffers}',
              ),
              Metric(
                label: 'ASR lost',
                value: durationText(snapshot.asrDroppedSamples ~/ 16),
              ),
              Metric(
                label: 'ASR failed',
                value: durationText(snapshot.asrFailedSamples ~/ 16),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class Metric extends StatelessWidget {
  const Metric({super.key, required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 96,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelSmall),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
      ],
    ),
  );
}

class RecoveryList extends StatelessWidget {
  const RecoveryList({
    super.key,
    required this.candidates,
    required this.onRecover,
  });
  final List<RecoveryCandidate> candidates;
  final ValueChanged<RecoveryCandidate> onRecover;

  @override
  Widget build(BuildContext context) {
    if (candidates.isEmpty) {
      return const Card(
        child: ListTile(
          leading: Icon(Icons.check_circle_outline),
          title: Text('No sessions to recover'),
        ),
      );
    }
    return Column(
      children: candidates
          .map(
            (candidate) => Card(
              child: ListTile(
                title: Text(candidate.sessionId),
                subtitle: Text(
                  'Committed ${durationText(candidate.committedMs)} · estimated RPO ${candidate.rpoKnown ? '${candidate.rpoMs} ms' : 'unknown'}\n'
                  'Repeat recovery three times to check idempotence. Refresh to clear the list.',
                ),
                trailing: FilledButton(
                  key: ValueKey('recover-${candidate.sessionId}'),
                  onPressed: () => onRecover(candidate),
                  child: Text(context.strings.recoverRecording),
                ),
              ),
            ),
          )
          .toList(),
    );
  }
}

class RecoveryVerification {
  const RecoveryVerification({
    required this.candidate,
    required this.attempt,
    required this.outcome,
    this.transcription,
    this.transcriptionFailed = false,
  });

  final RecoveryCandidate candidate;
  final int attempt;
  final RecoveryOutcome outcome;
  bool get rpoPass => outcome.rpoPass;
  String get measurement =>
      outcome.rpoKnown ? '${outcome.rpoMs} ms' : 'unknown';
  String get result => !outcome.rpoKnown
      ? 'Recovered · RPO unknown'
      : rpoPass
      ? 'Recovered'
      : 'Recovered · RPO failed';
  final RecoveryTranscriptionResult? transcription;
  final bool transcriptionFailed;

  bool get transcriptionPass => !transcriptionFailed;

  String get summary {
    final prefix = attempt == 1
        ? result
        : 'Idempotence check $attempt/3 complete';
    final status = outcome.rpoKnown ? (rpoPass ? ' · PASS' : ' · FAIL') : '';
    final recovery = '$prefix · ${outcome.state} · RPO $measurement$status';
    if (transcriptionFailed) {
      return '$recovery · ${l10n.audioRecoveredTranscriptionIsIncomplete}';
    }
    if (transcription != null) return '$recovery · ${transcription!.summary}';
    return recovery;
  }
}

class RecoveredSessionList extends StatelessWidget {
  const RecoveredSessionList({
    super.key,
    required this.sessions,
    required this.onVerifyAgain,
  });

  final List<RecoveryVerification> sessions;
  final ValueChanged<RecoveryCandidate> onVerifyAgain;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Recovery results', style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 6),
      ...sessions.map(
        (verification) => Card(
          key: ValueKey('recovered-${verification.candidate.sessionId}'),
          color: verification.rpoPass && verification.transcriptionPass
              ? const Color(0xFFE5F1E9)
              : const Color(0xFFFFE9E4),
          child: ListTile(
            leading: Icon(
              verification.rpoPass && verification.transcriptionPass
                  ? Icons.check_circle
                  : Icons.warning_amber_rounded,
            ),
            title: Text(
              verification.rpoPass && verification.transcriptionPass
                  ? 'Recovered'
                  : verification.rpoPass
                  ? context.strings.audioRecoveredTranscriptionIsIncomplete
                  : verification.result,
            ),
            subtitle: Text(
              '${verification.candidate.sessionId}\n'
              '${verification.outcome.state} · RPO ${verification.measurement} · '
              'Idempotence check ${verification.attempt}/3\n'
              '${verification.transcriptionFailed ? 'ASR catch-up failed' : verification.transcription?.summary ?? 'No ASR controller'}',
            ),
            trailing: verification.attempt >= 3
                ? const Text('3/3 ✓')
                : FilledButton.tonal(
                    key: ValueKey(
                      'reverify-${verification.candidate.sessionId}',
                    ),
                    onPressed: () => onVerifyAgain(verification.candidate),
                    child: Text('Verify ${verification.attempt + 1}/3'),
                  ),
          ),
        ),
      ),
    ],
  );
}

String durationText(int milliseconds) {
  final duration = Duration(milliseconds: milliseconds);
  final hours = duration.inHours.toString().padLeft(2, '0');
  final minutes = (duration.inMinutes % 60).toString().padLeft(2, '0');
  final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
  return '$hours:$minutes:$seconds';
}

String? eventCopy(String? event) => switch (event) {
  'photo' => 'Photo saved. Recording continues.',
  'image_pending' => 'Image timestamp captured. Saving image.',
  'image' => 'Image and anchor committed. Recording continues.',
  'image_failed' => 'Image commit failed. Recording continues.',
  'bookmark' => 'Bookmark committed using the audio sample clock.',
  'interruption_began' => 'Audio interrupted. Committed audio retained.',
  'interruption_ended' => 'Audio input restored. Interruption gap recorded.',
  'interruption_restart_retry' => 'Retrying audio input recovery.',
  'finalizing' || 'finalizing_after_error' => 'Flushing remaining samples…',
  'audio_interruption_recovery_failed' =>
    'Audio input unavailable. Remaining samples flushed and session closed.',
  'audio_persistence_failed' =>
    'Audio persistence failed. Check available storage.',
  'session_stopped' => 'Recording stopped and remaining samples saved.',
  'route_changed' => 'Audio route change recorded.',
  'asr_mode_changed' => 'ASR test mode changed.',
  'interruption_stress_started' => 'Started 100 interruption cycles.',
  'interruption_stress_progress' =>
    'Audio engine recovered. Continuing interruption cycles.',
  'interruption_stress_completed' => 'All 100 interruptions recovered.',
  'storage_pressure_controlled_stop' =>
    'Low-storage stop complete. Remaining samples flushed.',
  's1_5_application_background' => 'App entered background.',
  's1_5_application_foreground' => 'App entered foreground.',
  's1_5_protected_data_unavailable' =>
    'Device locked. Protected data unavailable.',
  's1_5_protected_data_available' =>
    'Device unlocked. Protected data available.',
  _ => null,
};
