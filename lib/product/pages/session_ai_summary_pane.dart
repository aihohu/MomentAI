import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_ports.dart';
import '../../core/ai/ai_session_engine.dart';
import '../../l10n/app_localization.dart';
import '../ai_chat_presentation.dart';
import '../ai_services.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../recording_summary_text.dart';
import '../session_ai_source.dart';
import '../widgets/ai_summary_result.dart';
import '../widgets/dialog_destructive_action.dart';
import 'ai_settings_page.dart';

class SessionAiSummaryPane extends StatefulWidget {
  const SessionAiSummaryPane({
    super.key,
    required this.sessionId,
    required this.services,
    required this.store,
    this.engine,
    required this.loadSource,
    this.onBusyChanged,
    this.onFirstSummarySaved,
    this.onPlay,
    this.sourceVersion,
    this.recordingTitle,
    this.recordingStartedAt,
  });
  final String sessionId;
  final AiServices services;
  final AiDocumentStore store;

  /// Owned by the record page when summary and chat share a workspace.
  final AiSessionEngine? engine;
  final Future<AiSourceSnapshot> Function() loadSource;
  final ValueChanged<bool>? onBusyChanged;
  final Future<void> Function(AiRun, String)? onFirstSummarySaved;
  final Future<void> Function(AiCitation)? onPlay;
  final Object? sourceVersion;
  final String? recordingTitle;
  final DateTime? recordingStartedAt;

  @override
  State<SessionAiSummaryPane> createState() => _SessionAiSummaryPaneState();
}

class _SessionAiSummaryPaneState extends State<SessionAiSummaryPane> {
  late final AiSessionEngine _engine;
  StreamSubscription<void>? _subscription;
  final _preview = ValueNotifier<AiRun?>(null);
  AiSourceSnapshot? _source;
  Set<String> _displayVersions = const {};
  Set<String>? _originalTitleVersions;
  ({String title, String fingerprint})? _legacySource;

  bool _matchesSummaryContent(AiRun run) {
    final source = _source;
    if (source == null) return false;
    if (run.summaryContentFingerprint != null) {
      return run.summaryContentFingerprint == source.summaryContentFingerprint;
    }
    // Older summaries with citations retain the exact submitted title.
    // Rebuild the full fingerprint before admitting a title-only change.
    final original = run.citations.firstOrNull;
    if (original != null && original.sessionId == source.sessionId) {
      // Playback ticks rebuild this pane. Hash the legacy transcript once.
      if (_legacySource?.title != original.recordTitle) {
        _legacySource = (
          title: original.recordTitle,
          fingerprint: source.withTitle(original.recordTitle).fingerprint,
        );
      }
      if (_legacySource?.fingerprint == run.sourceFingerprint) return true;
    }
    final startedAt = widget.recordingStartedAt;
    if (startedAt == null ||
        RecordingSummaryText.tryParse(run.text)?.suggestedTitle !=
            source.title) {
      return false;
    }
    // A saved summary may itself have replaced the localized date title.
    // This exception applies only to that summary, never to chat history.
    final versions = _originalTitleVersions ??= _defaultTitleVersions(
      source,
      startedAt,
    );
    return versions.contains(run.sourceFingerprint);
  }

  Set<String> _defaultTitleVersions(
    AiSourceSnapshot source,
    DateTime startedAt,
  ) {
    final versions = <String>{};
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = lookupAppLocalizations(locale);
      final input = source.withTitle(
        defaultSessionTitle(startedAt, strings: strings),
      );
      versions.add(input.fingerprint);
      final previous = input.legacyFingerprint(strings);
      if (previous != null) versions.add(previous);
    }
    return versions;
  }

  void _setSource(AiSourceSnapshot? source) {
    _source = source;
    _legacySource = null;
    _originalTitleVersions = null;
    _displayVersions = source == null
        ? const {}
        : displayVersionsForAiSources([source]);
  }

  AiChatModelOption? _pickedModel;
  AiChatModelOption? get _selectedModel => AiChatModelOption.selected(
    _engine.catalog,
    AiRunKind.summary,
    serviceId: _pickedModel?.serviceId,
    modelProfileId: _pickedModel?.model.id,
  );
  var _preparing = false;
  bool _reviewingAgain = false;
  String? _expandedResponse;

  void _reviewAgain() => setState(() {
    _expandedResponse = null;
    _reviewingAgain = true;
  });
  String? _error;
  int _sourceRefresh = 0;
  PopupMenuButton<String>? _actions;

  @override
  void didUpdateWidget(covariant SessionAiSummaryPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recordingStartedAt != widget.recordingStartedAt) {
      _originalTitleVersions = null;
    }
    if (oldWidget.sourceVersion != widget.sourceVersion) {
      _setSource(null);
      unawaited(_refreshSource());
    } else if (widget.recordingTitle != oldWidget.recordingTitle &&
        widget.recordingTitle != null) {
      // A rename alone must not remove and reinsert all the playback chips.
      _setSource(_source?.withTitle(widget.recordingTitle!));
      unawaited(_refreshSource());
    }
  }

  Future<void> _playQuote(AiCitation citation, AiRun run) async {
    final revision = _sourceRefresh;
    AiSourceSnapshot? fresh;
    try {
      fresh = await widget.loadSource();
    } on Object {
      // The recording may have been removed while reading the summary.
    }
    if (!mounted ||
        revision != _sourceRefresh ||
        !_engine.document.runs.contains(run) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (fresh == null ||
        fresh.fingerprint != _source?.fingerprint ||
        !citation.matchesPassage(fresh.sessionId, fresh.segments)) {
      setState(() => _setSource(fresh));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.citationSourceChanged)));
      return;
    }
    await widget.onPlay?.call(citation);
  }

  Future<void> _refreshSource() async {
    final revision = ++_sourceRefresh;
    try {
      final source = await widget.loadSource();
      if (mounted && revision == _sourceRefresh) {
        setState(() {
          if (_source == null) _error = null;
          _setSource(source);
        });
      }
    } catch (error) {
      if (mounted && revision == _sourceRefresh) {
        setState(() {
          _setSource(null);
          _error = l10n.couldNotReadTheRecordingSourceTry;
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _engine =
        widget.engine ??
        widget.services.createDetailEngine(widget.sessionId, widget.store);
    _preview.value = _engine.runningSummary;
    _subscription = _engine.changes.listen((_) => _onEngineChanged());
    unawaited(_load());
  }

  void _onEngineChanged() {
    if (!mounted) return;
    final running = _engine.runningSummary;
    final previous = _preview.value;
    if (running != null && previous != null && previous.id == running.id) {
      // The engine already coalesces summary deltas. Only repaint the body.
      _preview.value = running;
      return;
    }
    _preview.value = running;
    setState(() {});
  }

  Future<void> _load() async {
    final revision = ++_sourceRefresh;
    await _engine.ensureLoaded();
    try {
      final source = await widget.loadSource();
      if (!mounted) return;
      setState(() {
        if (revision == _sourceRefresh) {
          _setSource(source);
          _error = null;
        }
      });
    } catch (error) {
      if (mounted && revision == _sourceRefresh) {
        setState(
          () => _error = error is AiFailure
              ? error.message
              : l10n.couldNotReadTheRecordingTextTry,
        );
      }
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AiSettingsPage(services: widget.services),
      ),
    );
    if (!mounted) return;
    try {
      await _engine.refreshCatalog();
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = l10n.couldNotReadModelServiceSettingsTry);
    }
  }

  Future<void> _generate(
    AiSourceSnapshot displayedSource,
    AiChatModelOption displayedModel,
  ) async {
    if (_preparing || _engine.busy || _engine.dirty) return;
    setState(() {
      _preparing = true;
      _error = null;
    });
    _reportBusy(true);
    try {
      final source = await widget.loadSource();
      if (!mounted) return;
      if (source.text.trim().isEmpty) {
        setState(() {
          _setSource(source);
          _error = l10n.summaryReviewChanged;
        });
        return;
      }
      final request = await _engine.prepare(
        source,
        AiRunKind.summary,
        serviceId: _pickedModel != null ? displayedModel.serviceId : null,
        modelProfileId: _pickedModel != null ? displayedModel.model.id : null,
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      final target = displayedModel.configuration;
      if (!_engine.matchesSummaryPreview(request, displayedSource, target)) {
        setState(() {
          _setSource(source);
          _error = l10n.summaryReviewChanged;
        });
        return;
      }
      final onSaved = widget.onFirstSummarySaved;
      final title = source.title;
      await _engine.run(
        request,
        consent: true,
        onFirstSummarySaved: onSaved == null
            ? null
            : (run) => onSaved(run, title),
      );
      if (mounted && !_engine.dirty && _engine.saveError == null) {
        setState(() => _reviewingAgain = false);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is AiFailure
              ? error.message
              : l10n.aiSummaryFailedTryAgain;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _preparing = false);
        _reportBusy(false);
      }
    }
  }

  void _reportBusy(bool value) {
    final callback = widget.onBusyChanged;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted || !value) callback(value);
    });
  }

  Future<void> _showSummarySource() async {
    if (_engine.busy || _preparing) return;
    final choices = aiChatModelOptions(_engine.catalog);
    if (choices.isEmpty) {
      await _openSettings();
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
        children: [
          ListTile(
            title: Text(
              l10n.summaryModelMissing,
              style: Theme.of(sheetContext).textTheme.titleMedium,
            ),
          ),
          for (final choice in choices)
            ListTile(
              key: ValueKey('summary-choice-${choice.model.id}'),
              title: Text(choice.model.name),
              subtitle: Text('${choice.serviceName} · ${choice.model.modelId}'),
              trailing: choice == _selectedModel
                  ? const Icon(Icons.check)
                  : null,
              onTap: () {
                setState(() {
                  _pickedModel = choice;
                  _error = null;
                });
                Navigator.pop(sheetContext);
              },
            ),
          ListTile(
            key: const Key('ai-open-settings'),
            leading: const Icon(Icons.tune_rounded),
            title: Text(l10n.manageModelServices),
            onTap: () {
              Navigator.pop(sheetContext);
              unawaited(_openSettings());
            },
          ),
        ],
      ),
    );
  }

  Future<void> _clear() async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.deleteThisRecordingSAiSummary),
        content: Text(l10n.onlyAiGeneratedContentWillBeDeleted),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          DialogDestructiveAction(
            key: const Key('ai-confirm-clear'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.delete353),
          ),
        ],
      ),
    );
    if (approved == true && mounted) await _engine.clear(AiRunKind.summary);
  }

  Widget _reviewResult(AiRun run, Widget? actions, bool blocked) {
    final expanded = _expandedResponse == run.id;
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 20,
              color: context.productColors.error,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(l10n.summaryNeedsReview, style: theme.titleMedium),
            ),
            ?actions,
          ],
        ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            TextButton(
              key: const Key('summary-original'),
              onPressed: () =>
                  setState(() => _expandedResponse = expanded ? null : run.id),
              child: Text(expanded ? l10n.collapse : l10n.summaryViewRaw),
            ),
            if (!_reviewingAgain)
              TextButton(
                key: const Key('summary-review-again'),
                onPressed: blocked ? null : _reviewAgain,
                child: Text(l10n.regenerate),
              ),
          ],
        ),
        if (expanded)
          SelectableText(
            run.text,
            key: const Key('summary-raw-response'),
            style: theme.bodyLarge,
          ),
      ],
    );
  }

  Widget _result(AiRun run, Widget? actions) {
    final usable =
        run.status == AiRunStatus.complete || run.status == AiRunStatus.running;
    return AiSummaryResult(
      key: ValueKey(run.id),
      run: run,
      actions: actions,
      source: _source,
      onPlay: !usable || widget.onPlay == null
          ? null
          : (citation) => _playQuote(citation, run),
      sourceChanged:
          usable &&
          _displayVersions.isNotEmpty &&
          !_displayVersions.contains(run.sourceFingerprint) &&
          !_matchesSummaryContent(run),
    );
  }

  @override
  void dispose() {
    _reportBusy(false);
    unawaited(_subscription?.cancel());
    _preview.dispose();
    if (widget.engine == null) _engine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final summaries = _engine.document.runs.reversed.where(
      (run) => run.kind == AiRunKind.summary,
    );
    final latest = summaries.firstOrNull;
    final saved = summaries
        .where((run) => run.status == AiRunStatus.complete)
        .firstOrNull;
    final source = _source, model = _selectedModel;
    final needsReview = latest?.needsSummaryReview ?? false;
    final showReview = _reviewingAgain || (saved == null && !needsReview);
    final blocked =
        !_engine.loaded || _engine.busy || _preparing || _engine.dirty;
    // Reuse the menu when playback ticks so a long parsed summary stays cached.
    if (_actions?.enabled != !blocked ||
        _actions?.tooltip != l10n.summaryActions) {
      _actions = PopupMenuButton<String>(
        tooltip: l10n.summaryActions,
        icon: const Icon(Icons.more_horiz_rounded, size: 20),
        enabled: !blocked,
        onSelected: (value) =>
            value == 'regenerate' ? _reviewAgain() : unawaited(_clear()),
        itemBuilder: (_) => [
          PopupMenuItem(value: 'regenerate', child: Text(l10n.regenerate)),
          PopupMenuItem(value: 'delete', child: Text(l10n.deleteSummary)),
        ],
      );
    }
    final actions = _actions;
    return Column(
      key: const Key('session-ai-summary-pane'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_engine.loadError != null || _error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              _error ?? _engine.loadError!,
              key: const Key('ai-error'),
              style: TextStyle(color: context.productColors.error),
            ),
          ),
        if (!_engine.busy &&
            (_source == null && _error != null || _engine.loadError != null))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(onPressed: _load, child: Text(l10n.retry)),
          ),
        if (_engine.saveError != null) ...[
          const SizedBox(height: 8),
          Text(
            _engine.saveError!,
            style: TextStyle(color: context.productColors.error),
          ),
          if (_engine.dirty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('ai-retry-save'),
                onPressed: _engine.retrySave,
                child: Text(l10n.retrySavingNoModelCall),
              ),
            ),
        ],
        const SizedBox(height: 4),
        if (showReview && !_engine.busy && !_engine.dirty && source != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.summarySendTo,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  ListTile(
                    key: const Key('ai-summary-model-picker'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(model?.label ?? l10n.summaryModelMissing),
                    subtitle:
                        model != null && model.model.name != model.model.modelId
                        ? Text(
                            model.model.modelId,
                            style: Theme.of(context).textTheme.bodyMedium,
                          )
                        : null,
                    horizontalTitleGap: 4,
                    minVerticalPadding: 4,
                    titleTextStyle: Theme.of(context).textTheme.titleSmall,
                    trailing: const Icon(Icons.expand_more_rounded, size: 20),
                    onTap: blocked ? null : _showSummarySource,
                  ),
                  if (model != null)
                    Text(
                      model.service.endpoint.toString(),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  const Divider(height: 20),
                  const SizedBox(height: 2),
                  Text(
                    l10n.summarySendContent,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.summaryScope(
                      source.title,
                      localizedTextLayer(source.textLayer) ?? source.textLayer,
                    ),
                  ),
                  if (source.speakerText != null)
                    Text(l10n.aiHubSpeakerPayload),
                  if (source.hasGaps)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        l10n.theRecordingHasConfirmedGapsAiCannot,
                        key: const Key('ai-gap-warning'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.summaryLocalMedia,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 14),
                  if (source.text.trim().isEmpty)
                    Text(l10n.thisRecordingHasNoUsableTextFor)
                  else if (model != null)
                    FilledButton.icon(
                      key: const Key('ai-generate'),
                      onPressed: blocked
                          ? null
                          : () => _generate(source, model),
                      icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                      label: Text(
                        _reviewingAgain ? l10n.regenerate : l10n.aiSummary,
                      ),
                    ),
                  if (_reviewingAgain && (saved != null || needsReview))
                    TextButton(
                      onPressed: blocked
                          ? null
                          : () => setState(() => _reviewingAgain = false),
                      child: Text(l10n.cancel),
                    ),
                ],
              ),
            ),
          ),
        if (!showReview &&
            ((saved?.hasGaps ?? false) || (latest?.hasGaps ?? false)))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              l10n.theRecordingHasConfirmedGapsAiCannot,
              key: const Key('ai-gap-warning'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (latest != null && needsReview)
          _reviewResult(latest, saved == null ? actions : null, blocked)
        else if (latest != null)
          ValueListenableBuilder<AiRun?>(
            key: ValueKey(latest.id),
            valueListenable: _preview,
            builder: (context, progress, _) => _result(
              progress ?? latest,
              latest == saved || saved == null ? actions : null,
            ),
          ),
        if (saved != null && saved != latest) ...[
          const SizedBox(height: ProductMetrics.itemGap),
          KeyedSubtree(key: ValueKey(saved.id), child: _result(saved, actions)),
        ],
        if (_preparing && !_engine.busy)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(),
          ),
      ],
    );
  }
}
