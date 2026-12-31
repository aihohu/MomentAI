import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_ports.dart';
import '../../core/ai/ai_session_engine.dart';
import '../../core/asr/post_transcription.dart';
import '../../core/models/local_model_manager.dart';
import '../../core/models/local_model_manifest.dart';
import '../../core/session/session_experience_gateway.dart';
import '../../core/session/session_transfer_gateway.dart';
import '../../domain/session/recovery.dart';
import '../../domain/session/session_summary.dart';
import '../../domain/speaker/speaker_diarization.dart';
import '../../domain/timeline/timeline_item.dart';
import '../../domain/timeline/transcription_gap.dart';
import '../../domain/transcript/refined_full_text.dart';
import '../ai_services.dart';
import '../app_coordinator.dart';
import '../canonical_session_text.dart';
import '../full_text_reading_document.dart';
import '../full_text_search.dart';
import '../local_search.dart';
import '../post_recording_ai_preference.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../recording_summary_text.dart';
import '../session_ai_source.dart';
import '../session_detail_controller.dart';
import '../speaker_localization.dart';
import '../timeline_display_item.dart';
import '../timeline_turn.dart';
import '../widgets/dialog_destructive_action.dart';
import '../widgets/missing_original_photo.dart';
import '../widgets/product_system_bars.dart';
import '../widgets/product_timeline_card.dart';
import '../widgets/record_content_view.dart';
import '../widgets/searchable_full_text.dart';
import '../widgets/session_export_sheet.dart';
import '../widgets/session_playback_bar.dart';
import '../widgets/session_speaker_analysis.dart';
import '../widgets/speaker_editor_sheet.dart';
import '../widgets/timeline_search_bar.dart';
import '../widgets/virtual_full_text.dart';
import 'session_ai_page.dart';

enum _DetailOverflowAction {
  search,
  refine,
  analysis,
  speakers,
  export,
  rename,
  delete,
  previousChats,
}

class ProductSessionDetailPage extends StatefulWidget {
  const ProductSessionDetailPage({
    super.key,
    required this.session,
    required this.gateway,
    required this.coordinator,
    this.transcriptionMayBeFinishing = false,
    this.showSavedConfirmation = false,
    this.postRecordingAi,
    this.recoveryOutcome,
    this.recoveryTranscriptionFailed = false,
    this.initialSearchTarget,
    this.initialCitation,
    this.onAskAi,
    this.transferGateway = const NativeSessionTransferGateway(),
    this.aiServices,
    this.onOpenModels,
    this.postPreference,
    this.modelManager,
  });

  final SessionSummary session;
  final SessionExperienceGateway gateway;
  final AppCoordinator coordinator;
  final bool transcriptionMayBeFinishing;
  final bool showSavedConfirmation;
  final PostRecordingAiPreference? postRecordingAi;
  final RecoveryOutcome? recoveryOutcome;
  final bool recoveryTranscriptionFailed;
  final SearchNavigationTarget? initialSearchTarget;
  final AiCitation? initialCitation;
  final Future<void> Function(SessionSummary)? onAskAi;
  final SessionTransferGateway transferGateway;
  final AiServices? aiServices;
  final Future<void> Function()? onOpenModels;
  final PostLanguagePreference? postPreference;
  final LocalModelManager? modelManager;

  @override
  State<ProductSessionDetailPage> createState() =>
      _ProductSessionDetailPageState();
}

class _ProductSessionDetailPageState extends State<ProductSessionDetailPage> {
  static const _pageSize = 50;

  late final SessionDetailController _controller;
  late final AiServices _aiServices;
  late final AiDocumentStore _aiDocumentStore;
  late final AiSessionEngine _aiEngine;
  StreamSubscription<Object>? _aiSubscription;
  var _aiOpen = false;
  var _openingLegacyCitation = false;
  var _aiSummaryBusy = false;
  bool _streamLayout = false;
  bool _postAiHandled = false;
  bool _postAiPromptReady = false;
  final _timelineScrollController = ScrollController();
  final _fullTextScrollController = ScrollController();
  final _aiSummaryScrollController = ScrollController();
  final _timelineListKey = GlobalKey();
  final _fullTextListKey = GlobalKey();
  final _aiSummaryListKey = GlobalKey();
  final _fullTextContentKey = GlobalKey<SearchableFullTextState>();
  final _virtualFullTextKey = GlobalKey<VirtualFullTextState>();
  ScrollController get _scrollController => switch (_selectedView) {
    RecordContentView.timeline => _timelineScrollController,
    RecordContentView.fullText => _fullTextScrollController,
    RecordContentView.aiSummary => _aiSummaryScrollController,
  };
  GlobalKey get _listKey => switch (_selectedView) {
    RecordContentView.timeline => _timelineListKey,
    RecordContentView.fullText => _fullTextListKey,
    RecordContentView.aiSummary => _aiSummaryListKey,
  };
  final Map<String, GlobalKey> _timelineItemKeys = {};
  final Map<String, GlobalKey> _timelineTextKeys = {};
  final Map<String, TimelineTurn> _turnByItem = {};
  List<TimelineTurn> _turns = [];
  Object? _turnSources;
  Object? _turnRefinement;
  Object? _turnSpeakers;
  TimelineTextPreference? _turnPreference;
  late SessionSummary _session;
  Timer? _freshSessionTimer;
  Timer? _savedConfirmationTimer;
  var _visibleCount = _pageSize;
  TranscriptionPhase get _transcriptionPhase =>
      widget.gateway.transcriptionPhase(_session.sessionId);

  bool get _hasProcessingNotice =>
      _transcriptionPhase != TranscriptionPhase.idle ||
      _controller.fullTextRefinement.status ==
          FullTextRefinementStatus.processing ||
      _controller.fullTextRefinement.status == FullTextRefinementStatus.failed;
  var _showSavedConfirmation = false;
  var _deleting = false;
  var _manualRefinementBusy = false;

  bool get _canRefine =>
      _controller.canPlay &&
      !_deleting &&
      !_manualRefinementBusy &&
      !_controller.speakerDiarizationBusy &&
      !_controller.exporting &&
      !_controller.sharing &&
      !widget.coordinator.hasActiveCapture &&
      !widget.coordinator.isBusy &&
      !widget.coordinator.isModelOperationActive &&
      !_transcriptionPhase.isProcessing;

  bool get _usesCloudFullText =>
      _controller.hasCloudFullText &&
      _session.status == SessionStatus.completed &&
      !_session.hasConfirmedGaps &&
      !_session.hasTranscriptionGaps;

  String get _refineLabel =>
      _transcriptionPhase != TranscriptionPhase.incomplete &&
          _controller.fullTextRefinement.document == null &&
          !_usesCloudFullText
      ? (_session.transcriptCount == 0
            ? l10n.transcribeRecording
            : l10n.manualRefinementStart)
      : l10n.transcribeRecordingAgain;
  var _selectedView = RecordContentView.timeline;
  var _timelineTextPreference = TimelineTextPreference.refined;
  var _followPlaybackPosition = true;
  String? _projectionSignature;
  String? _lastPlaybackItemId;
  var _playbackRevealGeneration = 0;
  final _searchFieldController = TextEditingController();
  final _searchFocusNode = FocusNode();
  var _searchOpen = false;
  var _searchQuery = '';
  List<RecordSearchHit> _searchHits = const [];
  final _searchSelections = <RecordContentView, RecordSearchHit?>{};
  var _activeSearchIndex = -1;
  var _initialSearchApplied = false;
  List<TimelineItem>? _citationTimeline;
  FullTextRefinementSnapshot? _citationRefinement;
  ({List<TimelineDisplayItem> items, int sample})? _citedPassage;
  TimelineDisplayItem? get _citedSegment => _citedPassage?.items.first;
  bool _initialCitationPending = true;
  bool _centerOnCitation = false;
  List<TimelineItem>? _lastSearchTimeline;
  Object? _lastSearchRefinement;
  Object? _lastSearchSpeakers;
  TimelineTextPreference? _lastSearchPreference;
  RecordContentView? _lastSearchView;
  FullTextSearchDocument? _fullTextDocument;
  List<FullTextAttachment> _fullTextAttachments = const [];
  Map<int, String?> _fullTextSpeakerLabels = const {};
  List<TimelineItem>? _fullTextSources;
  Object? _fullTextRefinementSource;
  Object? _fullTextSpeakerSource;
  String? _searchNotice;

  String? _presentationLanguage;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribe to route visibility so a transient menu can defer a prompt.
    if (widget.postRecordingAi != null &&
        ModalRoute.isCurrentOf(context) == true) {
      _schedulePostRecordingAi();
    }
    final language = context.strings.localeName;
    if (_presentationLanguage == language) return;
    _presentationLanguage = language;
    // Only presentation caches depend on locale. Recording data stays intact.
    _turnSources = null;
    _fullTextDocument = null;
    _lastSearchTimeline = null;
  }

  bool get _canUseAi =>
      !widget.coordinator.hasActiveCapture &&
      [
        SessionStatus.completed,
        SessionStatus.completedWithGaps,
      ].contains(_session.status);

  @override
  void initState() {
    super.initState();
    _aiServices = widget.aiServices ?? AiServices.platform();
    _aiDocumentStore = _aiServices.documentStore(widget.session.directory);
    final activeTask = _aiServices.attachPostRecordingTask(
      widget.session.sessionId,
    );
    if (activeTask != null &&
        widget.initialSearchTarget == null &&
        widget.initialCitation == null) {
      _selectedView = RecordContentView.aiSummary;
    }
    _aiEngine =
        activeTask ??
        _aiServices.acquireDetailEngine(
          widget.session.sessionId,
          _aiDocumentStore,
        );
    // The summary pane owns the live text. Rebuild the surrounding detail
    // and player only when one of their controls actually changes.
    _aiSubscription = _aiEngine.changes
        .map(
          (_) => (
            _aiEngine.busy,
            _aiEngine.dirty,
            _aiEngine.runningSummary?.id,
            _aiEngine.document.conversations.isNotEmpty,
          ),
        )
        .distinct()
        .listen((_) {
          if (mounted) setState(() {});
        });
    _session = widget.session;
    widget.coordinator.addListener(_syncSessionTitle);
    widget.gateway.gapRepairs?.addListener(_onGapRepair);
    if (widget.onAskAi != null) unawaited(_aiEngine.ensureLoaded());
    final searchTarget = widget.initialSearchTarget;
    if (searchTarget != null) {
      if (searchTarget.playbackId == null) {
        _selectedView = RecordContentView.fullText;
      }
      _searchOpen = true;
      _searchQuery = searchTarget.query;
      _searchFieldController.text = _searchQuery;
      _followPlaybackPosition = false;
    }
    _controller = SessionDetailController(
      session: widget.session,
      gateway: widget.gateway,
      transferGateway: widget.transferGateway,
      waitForPlaybackStart: widget.initialCitation != null,
    );
    _controller.addListener(_handleControllerChange);
    _showSavedConfirmation = widget.showSavedConfirmation;
    unawaited(_controller.initialize());
    final preference = widget.postRecordingAi;
    if (preference != null) unawaited(_preparePostRecordingAi(preference));
    _syncTranscriptionPolling();
    if (_showSavedConfirmation) {
      _savedConfirmationTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _showSavedConfirmation = false);
      });
    }
  }

  void _updateSession(SessionSummary current) {
    setState(() => _session = current);
    _controller.updateSession(current);
  }

  void _syncSessionTitle() {
    final current = widget.coordinator.sessions
        .where((record) => record.sessionId == _session.sessionId)
        .firstOrNull;
    if (current != null &&
        current.directory == _session.directory &&
        current.startedAt.isAtSameMomentAs(_session.startedAt) &&
        (current.title != _session.title ||
            current.hasTranscriptionGaps != _session.hasTranscriptionGaps)) {
      _updateSession(current);
    }
  }

  void _onGapRepair() {
    final activity = widget.gateway.gapRepairs;
    if (!mounted ||
        activity == null ||
        !activity.concerns(_session.sessionId)) {
      return;
    }
    _syncTranscriptionPolling();
    setState(() {});
    if (!activity.running(_session.sessionId)) {
      unawaited(_controller.refreshAfterRepair());
    }
  }

  void _syncTranscriptionPolling() {
    final processing =
        _transcriptionPhase.isProcessing ||
        _controller.fullTextRefinement.status ==
            FullTextRefinementStatus.processing;
    if (processing) {
      _freshSessionTimer ??= Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_controller.refreshContent()),
      );
    } else {
      _freshSessionTimer?.cancel();
      _freshSessionTimer = null;
    }
  }

  @override
  void dispose() {
    _freshSessionTimer?.cancel();
    _savedConfirmationTimer?.cancel();
    _controller.removeListener(_handleControllerChange);
    _controller.dispose();
    unawaited(_aiSubscription?.cancel());
    widget.gateway.gapRepairs?.removeListener(_onGapRepair);
    widget.coordinator.removeListener(_syncSessionTitle);
    _aiServices.releaseDetailEngine(_aiEngine);
    _timelineScrollController.dispose();
    _fullTextScrollController.dispose();
    _aiSummaryScrollController.dispose();
    _searchFieldController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<AiSourceSnapshot> _loadAiSource() => loadSessionAiSource(
    sessionId: _session.sessionId,
    coordinator: widget.coordinator,
    gateway: widget.gateway,
  );

  Future<void> _openAi({bool previousChats = false}) async {
    if (_aiOpen || _deleting || _aiEngine.busy || _aiEngine.dirty) return;
    setState(() => _aiOpen = true);
    _searchFocusNode.unfocus();
    try {
      final open = widget.onAskAi;
      if (!previousChats && open != null) {
        await open(_session);
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (chatContext) => SessionAiPage(
            sessionId: _session.sessionId,
            recordTitle: _session.title,
            services: _aiServices,
            store: _aiDocumentStore,
            engine: _aiEngine,
            loadSource: _loadAiSource,
            onOpenCitation: (citation) =>
                _openLegacyCitation(chatContext, citation),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _aiOpen = false);
        // A citation can open a second detail route for this recording.
        // Reconcile edits made there before reusing this reader or its export.
        await _controller.refreshContent();
      }
    }
  }

  Future<void> _openLegacyCitation(
    BuildContext chatContext,
    AiCitation citation,
  ) async {
    if (_openingLegacyCitation || citation.sessionId != _session.sessionId) {
      return;
    }
    final route = ModalRoute.of(chatContext);
    if (route == null || !route.isCurrent) return;
    _openingLegacyCitation = true;
    try {
      final source = await widget.coordinator.sessionRepository.getSession(
        citation.sessionId,
      );
      if (!mounted || !chatContext.mounted || !route.isCurrent) return;
      await Navigator.of(chatContext).push<void>(
        MaterialPageRoute(
          builder: (_) => ProductSessionDetailPage(
            session: source,
            initialCitation: citation,
            gateway: widget.gateway,
            coordinator: widget.coordinator,
            onAskAi: widget.onAskAi,
            transferGateway: widget.transferGateway,
            aiServices: _aiServices,
            onOpenModels: widget.onOpenModels,
            postPreference: widget.postPreference,
            modelManager: widget.modelManager,
          ),
        ),
      );
    } catch (_) {
      if (chatContext.mounted && route.isCurrent) {
        ScaffoldMessenger.of(
          chatContext,
        ).showSnackBar(SnackBar(content: Text(l10n.citationSourceChanged)));
      }
    } finally {
      _openingLegacyCitation = false;
    }
  }

  Future<void> _preparePostRecordingAi(
    PostRecordingAiPreference preference,
  ) async {
    // Only a newly saved recording receives this preference. Keep its engine
    // alive across navigation while an already enabled automatic job waits.
    _aiServices.retainDetailEngine(_aiEngine);
    final coordinator = widget.coordinator;
    final gateway = widget.gateway;
    final saved = _session;
    try {
      await preference.initialize();
      if (!preference.automatic) {
        if (mounted) {
          _postAiPromptReady = true;
          _schedulePostRecordingAi();
          WidgetsBinding.instance.ensureVisualUpdate();
        }
        return;
      }
      if (!(saved.status == SessionStatus.completed ||
          saved.status == SessionStatus.completedWithGaps)) {
        return;
      }
      await _aiEngine.ensureLoaded();
      if (_aiEngine.catalog.defaultSummaryModelId == null) return;
      while (!coordinator.isDisposed && preference.automatic) {
        final phase = gateway.transcriptionPhase(saved.sessionId);
        if (phase == TranscriptionPhase.incomplete) return;
        if (phase == TranscriptionPhase.idle && !coordinator.hasActiveCapture) {
          final refinement = await gateway.fullTextRefinement(saved.directory);
          if (refinement.status != FullTextRefinementStatus.processing) break;
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      if (coordinator.isDisposed || !preference.automatic) return;
      await _offerPostRecordingAi(
        preference,
        coordinator,
        gateway,
        automatic: true,
      );
    } catch (error) {
      _showPostAiError(error);
    } finally {
      _aiServices.releaseDetailEngine(_aiEngine);
    }
  }

  void _showPostAiError(Object error) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error is AiFailure ? error.message : l10n.operationFailedTryAgain,
          ),
        ),
      );
    }
  }

  void _schedulePostRecordingAi() {
    if (!_postAiPromptReady ||
        widget.postRecordingAi == null ||
        _postAiHandled ||
        !_canUseAi ||
        _controller.loadingTimeline ||
        _controller.loadingFullTextRefinement ||
        _controller.loadingSpeakerDiarization ||
        _transcriptionPhase != TranscriptionPhase.idle ||
        _controller.fullTextRefinement.status ==
            FullTextRefinementStatus.processing) {
      return;
    }
    if (canonicalSessionText(
      timeline: _controller.timeline,
      refinement: _controller.fullTextRefinement,
    ).fullText.trim().isEmpty) {
      return;
    }
    _postAiHandled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ModalRoute.isCurrentOf(context) != true) {
        _postAiHandled = false;
        return;
      }
      unawaited(
        _offerPostRecordingAi(
          widget.postRecordingAi!,
          widget.coordinator,
          widget.gateway,
          automatic: false,
        ),
      );
    });
  }

  Future<void> _offerPostRecordingAi(
    PostRecordingAiPreference preference,
    AppCoordinator coordinator,
    SessionExperienceGateway gateway, {
    required bool automatic,
  }) async {
    final sessionId = _session.sessionId;
    // This job can outlive the detail page. Check again after asynchronous
    // reads and immediately before sending, even if a prompt was accepted.
    bool ready() =>
        !coordinator.isDisposed &&
        gateway.transcriptionPhase(sessionId) == TranscriptionPhase.idle;
    try {
      await _aiEngine.ensureLoaded();
      if ((!automatic && !mounted) ||
          !ready() ||
          !_aiEngine.loaded ||
          _aiEngine.busy ||
          _aiEngine.document.runs.any((r) => r.kind == AiRunKind.summary)) {
        return;
      }
      await _aiEngine.refreshCatalog();
      // A record is always saved, including when no default model is configured.
      if (_aiEngine.catalog.defaultSummaryModelId == null) return;
      final target = _aiEngine.catalog.resolve(AiRunKind.summary);
      final source = await loadSessionAiSource(
        sessionId: sessionId,
        coordinator: coordinator,
        gateway: gateway,
        expectedRecording: _session,
      );
      if (source.text.trim().isEmpty || !ready()) return;
      var rememberChoice = false;
      if (!automatic) {
        if (!mounted) return;
        if (ModalRoute.isCurrentOf(context) != true) {
          _postAiHandled = false;
          return;
        }
        final choice = await showDialog<bool>(
          context: context,
          builder: (dialog) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
              scrollable: true,
              title: Text(l10n.postAiAskTitle),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.postAiSendScope(
                      '${target.serviceName} · ${target.modelName} (${target.endpoint.host})',
                    ),
                  ),
                  const SizedBox(height: ProductMetrics.itemGap),
                  CheckboxListTile(
                    key: const Key('post-ai-always'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: rememberChoice,
                    title: Text(l10n.postAiAlways),
                    subtitle: Text(l10n.postAiDefaultNote),
                    onChanged: (v) => update(() => rememberChoice = v ?? false),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(l10n.postAiLater),
                ),
                FilledButton(
                  key: const Key('post-ai-generate'),
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(l10n.aiSummary),
                ),
              ],
            ),
          ),
        );
        if (choice != true || !mounted) return;
      }
      if (!ready() || (automatic && !preference.automatic)) return;
      if (mounted) setState(() => _selectedView = RecordContentView.aiSummary);
      await _aiServices.runPostRecordingTask(_aiEngine, () async {
        final currentSource = await loadSessionAiSource(
          sessionId: sessionId,
          coordinator: coordinator,
          gateway: gateway,
          expectedRecording: _session,
        );
        if (currentSource.text.trim().isEmpty || _aiEngine.busy || !ready()) {
          return;
        }
        final request = await _aiEngine.prepare(
          currentSource,
          AiRunKind.summary,
        );
        if (!automatic &&
            !_aiEngine.matchesSummaryPreview(request, source, target)) {
          throw AiFailure(l10n.summaryReviewChanged);
        }
        if (rememberChoice) {
          try {
            await preference.setAutomatic(true);
          } on Exception {
            throw AiFailure(l10n.postAiPreferenceError);
          }
        }
        if (!ready() ||
            (automatic && !preference.automatic) ||
            _aiEngine.document.runs.any(
              (run) => run.kind == AiRunKind.summary,
            )) {
          return;
        }
        final onSaved = _firstSummaryHandler(coordinator, _session);
        final title = currentSource.title;
        await _aiEngine.run(
          request,
          consent: true,
          onFirstSummarySaved: (run) => onSaved(run, title),
        );
      });
    } catch (error) {
      _showPostAiError(error);
    }
  }

  Future<void> Function(AiRun, String) _firstSummaryHandler(
    AppCoordinator coordinator,
    SessionSummary recording,
  ) => (run, original) async {
    final title = RecordingSummaryText.tryParse(run.text)?.validTitle(original);
    if (coordinator.isDisposed) return;
    if (title != null) {
      try {
        await coordinator.applySummaryTitle(recording, original, title);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(l10n.summaryTitleNotSaved),
              action: SnackBarAction(
                label: l10n.retryRename,
                onPressed: () => unawaited(
                  _firstSummaryHandler(coordinator, recording)(run, original),
                ),
              ),
            ),
          );
        }
      }
    }
    if (!coordinator.isDisposed) await coordinator.refreshSessions();
  };

  void _handleControllerChange() {
    _schedulePostRecordingAi();
    if (_controller.playbackBusy) _initialCitationPending = false;
    _syncTranscriptionPolling();
    final projection = _controller.projection(_timelineTextPreference);
    final previous = _projectionSignature;
    _projectionSignature = projection.signature;
    if (previous != null &&
        (previous != projection.signature ||
            !identical(
              _turnSpeakers,
              _controller.speakerDiarization.document,
            ))) {
      // Keep the header in view when asynchronously loaded speaker or text data
      // expands the content above the first timeline entry.
      if (_timelineScrollController.hasClients &&
          _timelineScrollController.position.extentBefore > 0) {
        _restoreVisibleAnchorAfterBuild(_captureVisibleAnchor());
      }
    }

    final currentPlaybackItemId = _controller.currentPlaybackItemId;
    final previousPlaybackItemId = _lastPlaybackItemId;
    _lastPlaybackItemId = currentPlaybackItemId;
    if (currentPlaybackItemId == null) {
      if (previousPlaybackItemId != null) {
        _playbackRevealGeneration += 1;
        _followPlaybackPosition = true;
      }
    } else if (currentPlaybackItemId != previousPlaybackItemId &&
        _followPlaybackPosition) {
      _scheduleRevealPlaybackItem(currentPlaybackItemId);
    }
    _refreshSearchHits(projection);
    _refreshCitation(projection);
  }

  ({List<TimelineDisplayItem> items, int sample})? _resolveCitation(
    TimelineDisplayProjection sourceProjection,
    AiCitation citation,
  ) {
    final rows = citationSegments(
      _session,
      _controller.timeline,
      _controller.fullTextRefinement,
      sourceProjection,
    );
    final match = citation.resolvePassage(_session.sessionId, rows);
    if (match == null) return null;
    final ids = match.parts.map((s) => s.segmentId).toSet();
    final items = sourceProjection.items
        .where(
          (i) => i.source.isTranscript && ids.contains(i.source.playbackId),
        )
        .toList();
    if (items.length != match.parts.length) return null;
    return (items: items, sample: match.sample);
  }

  bool get _canPlaySummary =>
      _controller.canPlay &&
      !_session.showAudioGapWarning &&
      !_session.recoveryGapUnconfirmed &&
      !_controller.loadingTimeline &&
      !_controller.loadingFullTextRefinement &&
      _controller.timelineError == null;

  Future<void> _playSummary(AiCitation citation) async {
    if (!_canPlaySummary || _controller.playbackBusy) return;
    final item = _resolveCitation(
      _controller.projection(TimelineTextPreference.refined),
      citation,
    );
    if (item == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.citationSourceChanged)));
      return;
    }
    await _play(item.items.first.source, citationSample: item.sample);
  }

  void _refreshCitation(TimelineDisplayProjection projection) {
    final citation = widget.initialCitation;
    if (citation == null ||
        _controller.loadingTimeline ||
        _controller.timelineError != null ||
        _controller.loadingFullTextRefinement ||
        (identical(_citationTimeline, _controller.timeline) &&
            identical(_citationRefinement, _controller.fullTextRefinement))) {
      return;
    }
    _citationTimeline = _controller.timeline;
    _citationRefinement = _controller.fullTextRefinement;
    final sourceProjection =
        _timelineTextPreference == TimelineTextPreference.refined
        ? projection
        : _controller.projection(TimelineTextPreference.refined);
    _citedPassage = _resolveCitation(sourceProjection, citation);
    final segment = _citedSegment;
    if (!_initialCitationPending || segment == null) return;
    _initialCitationPending = false;
    _centerOnCitation = true;
    _updateTimelineTurns(projection);
    _controller.cueCitationAtSample(_citedPassage!.sample);
    _scheduleRevealPlaybackItem(
      segment.source.playbackId,
      forceAlignment: true,
      forNavigation: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return AnimatedBuilder(
      animation: Listenable.merge([_controller, widget.coordinator]),
      builder: (context, _) {
        return PopScope(
          canPop: !_deleting,
          child: Scaffold(
            appBar: AppBar(
              centerTitle: true,
              titleSpacing: 4,
              title: Text(
                _session.title.isEmpty
                    ? l10n.untitledRecording
                    : _session.title,
              ),
              actions: [
                PopupMenuButton<_DetailOverflowAction>(
                  key: const Key('product-session-actions'),
                  tooltip: l10n.recordingActions,
                  position: PopupMenuPosition.under,
                  icon: const Icon(Icons.more_horiz_rounded),
                  onSelected: (action) {
                    switch (action) {
                      case _DetailOverflowAction.previousChats:
                        unawaited(_openAi(previousChats: true));
                        return;
                      case _DetailOverflowAction.search:
                        _toggleSearch();
                        return;
                      case _DetailOverflowAction.analysis:
                        unawaited(_showSpeakerAnalysis());
                        return;
                      case _DetailOverflowAction.speakers:
                        final id = _currentSpeakers?.speakerIds.firstOrNull;
                        if (id != null) {
                          unawaited(_editSpeaker(id, chooseSpeaker: true));
                        }
                        return;
                      case _DetailOverflowAction.refine:
                        unawaited(_startManualRefinement());
                        return;
                      case _DetailOverflowAction.export:
                        unawaited(_showExportSheet());
                        return;
                      case _DetailOverflowAction.rename:
                        if (_canEditRecord) unawaited(_rename());
                        return;
                      case _DetailOverflowAction.delete:
                        if (_canEditRecord) unawaited(_confirmDelete());
                        return;
                    }
                  },
                  itemBuilder: (_) => [
                    _menuItem(
                      _DetailOverflowAction.search,
                      key: const Key('detail-search-toggle'),
                      icon: _searchOpen
                          ? Icons.search_off_rounded
                          : Icons.search_rounded,
                      label: _searchOpen
                          ? l10n.closeSearch
                          : l10n.searchRecordingContent,
                      enabled:
                          !_deleting &&
                          _selectedView != RecordContentView.aiSummary,
                    ),
                    _menuItem(
                      _DetailOverflowAction.rename,
                      key: const Key('rename-product-session'),
                      icon: Icons.edit_outlined,
                      label: l10n.rename,
                      enabled: _canEditRecord,
                    ),
                    _menuItem(
                      _DetailOverflowAction.export,
                      key: const Key('product-session-export'),
                      icon: Icons.ios_share_rounded,
                      label: l10n.shareAndExport,
                      enabled: _session.exportAvailable && !_deleting,
                    ),
                    const PopupMenuDivider(),
                    _menuItem(
                      _DetailOverflowAction.refine,
                      key: const Key('detail-refine-fulltext'),
                      icon: Icons.transcribe_outlined,
                      label: _refineLabel,
                      enabled: _canRefine,
                    ),
                    _menuItem(
                      _DetailOverflowAction.analysis,
                      key: const Key('detail-speaker-analysis'),
                      icon: Icons.record_voice_over_outlined,
                      label: l10n.speakerAnalysis,
                    ),
                    if (_selectedView != RecordContentView.aiSummary &&
                        _currentSpeakers?.speakerIds.isNotEmpty == true)
                      _menuItem(
                        _DetailOverflowAction.speakers,
                        key: const Key('detail-review-speakers'),
                        icon: Icons.people_outline_rounded,
                        label: l10n.manageSpeakers,
                        enabled:
                            !_controller.speakerDiarizationBusy &&
                            _controller.speakerDiarization.status !=
                                SpeakerDiarizationStatus.processing,
                      ),
                    if (widget.onAskAi != null &&
                        _aiEngine.document.conversations.isNotEmpty)
                      _menuItem(
                        _DetailOverflowAction.previousChats,
                        icon: Icons.history_rounded,
                        label: l10n.recordPreviousChats,
                      ),
                    const PopupMenuDivider(),
                    _menuItem(
                      _DetailOverflowAction.delete,
                      key: const Key('delete-product-session'),
                      icon: Icons.delete_outline_rounded,
                      label: l10n.deleteRecording,
                      enabled: _canEditRecord,
                    ),
                  ],
                ),
                const SizedBox(width: 4),
              ],
            ),
            body: LayoutBuilder(
              builder: (context, constraints) => Column(
                children: [
                  if (_searchOpen)
                    ConstrainedBox(
                      // Size to the search content, then give all remaining space
                      // to the timeline. Two flex children would reserve half the
                      // body even when the search field is almost empty.
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight * 0.75,
                      ),
                      child: SingleChildScrollView(
                        key: const Key('detail-search-panel'),
                        primary: false,
                        child: TimelineSearchBar(
                          controller: _searchFieldController,
                          focusNode: _searchFocusNode,
                          hidePreview:
                              MediaQuery.viewInsetsOf(context).bottom > 0 ||
                              constraints.maxHeight < 400,
                          query: _searchQuery,
                          hits: _searchHits,
                          activeIndex: _activeSearchIndex,
                          onChanged: _changeSearchQuery,
                          onSubmitted: () =>
                              _navigateSearchHit(_activeSearchIndex),
                          onPrevious: () =>
                              _navigateSearchHit(_activeSearchIndex - 1),
                          onNext: () =>
                              _navigateSearchHit(_activeSearchIndex + 1),
                          onPlay:
                              _activeSearchHit?.playbackItem != null &&
                                  _controller.canPlay &&
                                  !_controller.playbackBusy
                              ? () {
                                  _searchFocusNode.unfocus();
                                  _play(_activeSearchHit!.playbackItem!);
                                }
                              : null,
                          notice: _searchNotice,
                          isFullText:
                              _selectedView == RecordContentView.fullText,
                          viewSwitcher: PopupMenuButton<RecordContentView>(
                            key: const Key('detail-search-view-menu'),
                            tooltip: l10n.switchSearchView,
                            initialValue: _selectedView,
                            onSelected: _changeSelectedView,
                            icon: const Icon(Icons.manage_search_rounded),
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                key: Key('detail-search-view-timeline'),
                                value: RecordContentView.timeline,
                                child: Text(l10n.timeline),
                              ),
                              PopupMenuItem(
                                key: Key('detail-search-view-fulltext'),
                                value: RecordContentView.fullText,
                                child: Text(l10n.fullText),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: Stack(
                      children: [
                        SafeArea(
                          top: false,
                          child: NotificationListener<ScrollNotification>(
                            onNotification: _handleDetailScroll,
                            child: RefreshIndicator(
                              onRefresh: _controller.refreshContent,
                              child: _body(context),
                            ),
                          ),
                        ),
                        if (_showsReturnToPlayback)
                          Positioned(
                            right: 20,
                            bottom: 16,
                            child: FilledButton.tonalIcon(
                              key: const Key('detail-return-to-playback'),
                              onPressed: _returnToPlaybackPosition,
                              icon: const Icon(Icons.my_location_rounded),
                              label: Text(l10n.backToPlaybackPosition),
                            ),
                          ),
                        if (_deleting) const _DeletingOverlay(),
                      ],
                    ),
                  ),
                  if (_selectedView == RecordContentView.aiSummary &&
                      _aiEngine.runningSummary != null)
                    _SummaryProgressBar(onStop: _aiEngine.cancel),
                ],
              ),
            ),
            bottomNavigationBar: SessionPlaybackBar(
              controller: _controller,
              showAi: _canUseAi,
              onAi:
                  _deleting ||
                      _aiOpen ||
                      _aiSummaryBusy ||
                      _aiEngine.busy ||
                      _aiEngine.dirty
                  ? null
                  : _openAi,
            ),
          ),
        );
      },
    );
  }

  Widget _body(BuildContext context) {
    if (_controller.loadingTimeline && _controller.timeline.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final items = _controller.timeline;
    final timelineProjection = _controller.projection(_timelineTextPreference);
    _updateTimelineTurns(timelineProjection);
    final transcripts = committedTranscripts(
      timelineProjection.items.map((item) => item.source),
    );
    final pendingGapIds = pendingTranscriptionGaps(
      items,
    ).map((item) => item.playbackId).toSet();
    final postRun = widget.gateway.postRun(_session.sessionId);
    final totalCount = switch (_selectedView) {
      RecordContentView.timeline => _turns.length,
      RecordContentView.fullText => transcripts.length,
      RecordContentView.aiSummary => 0,
    };
    final count = _selectedView == RecordContentView.timeline
        ? _visibleCount.clamp(0, totalCount)
        : totalCount;
    final virtualFullText =
        _selectedView == RecordContentView.fullText &&
        (_displayFullText.text.length > 8000 ||
            _fullTextAttachments.isNotEmpty ||
            _fullTextSpeakerLabels.isNotEmpty);
    // One last layout after the stream ends replaces the fixed stop bar
    // with the model footer. Keep following through that frame only.
    if (_selectedView == RecordContentView.aiSummary &&
        _aiEngine.runningSummary != null) {
      _streamLayout = true;
    } else if (_streamLayout) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _aiEngine.runningSummary == null) _streamLayout = false;
      });
    }
    final children = <Widget>[
      if (_citationTimeline != null &&
          _citedSegment == null &&
          _controller.timelineError == null &&
          !_hasProcessingNotice)
        Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(l10n.citationSourceChanged),
          ),
        ),
      _SessionHeader(
        session: _session,
        refinementReady: _controller.fullTextRefinement.document != null,
      ),
      if (_showSavedConfirmation && !_hasProcessingNotice) ...[
        const SizedBox(height: 12),
        _CaptureSavedBanner(hasGaps: _session.showAudioGapWarning),
      ],
      if (_session.showAudioGapWarning && widget.recoveryOutcome == null) ...[
        const SizedBox(height: 12),
        const _IntegrityWarning(),
      ],
      if (_session.isAudioImport &&
          _session.transcriptCount == 0 &&
          _controller.fullTextRefinement.document == null &&
          !_hasProcessingNotice) ...[
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.audio_file_outlined),
          title: Text(l10n.audioSavedTranscribeLater),
          trailing: TextButton(
            key: const Key('imported-audio-transcribe'),
            onPressed: _canRefine ? _startManualRefinement : null,
            child: Text(l10n.transcribeRecording),
          ),
        ),
      ],
      if (postRun case final run?
          when run.gapStartSample == null ||
              _selectedView != RecordContentView.timeline)
        AnimatedBuilder(
          animation: run,
          builder: (_, _) => Row(
            children: [
              Expanded(
                child: LinearProgressIndicator(
                  value: run.progress > 0 ? run.progress : null,
                ),
              ),
              TextButton(
                onPressed: run.cancelled || run.committing ? null : run.cancel,
                child: Text(l10n.cancelPostTranscription),
              ),
            ],
          ),
        ),
      if (_session.importedFromSessionId.isNotEmpty) ...[
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: EdgeInsets.all(14),
            child: Text(l10n.thisImportedRecordingPreservesTheOriginalAudio),
          ),
        ),
      ],
      if (widget.recoveryOutcome != null) ...[
        const SizedBox(height: 12),
        _RecoveryResultBanner(
          outcome: widget.recoveryOutcome!,
          transcriptionFailed: widget.recoveryTranscriptionFailed,
        ),
      ],
      if (_hasProcessingNotice && postRun?.gap == null) ...[
        const SizedBox(height: 12),
        _TranscriptionBanner(
          hasText:
              _controller.fullTextRefinement.status !=
                  FullTextRefinementStatus.failed ||
              _controller
                  .projection(TimelineTextPreference.refined)
                  .items
                  .any(
                    (row) =>
                        row.source.isTranscript &&
                        row.displayText.trim().isNotEmpty,
                  ),
          phase: _transcriptionPhase,
          onRetry: _canRefine ? _startManualRefinement : null,
          failed:
              _controller.fullTextRefinement.status ==
              FullTextRefinementStatus.failed,
        ),
      ],
      if (_controller.timelineError != null) ...[
        const SizedBox(height: 12),
        _TimelineError(onRetry: _controller.refreshTimeline),
      ],
      const SizedBox(height: ProductMetrics.inlineGap),
      RecordContentSwitcher(
        groupName: 'detail',
        selected: _selectedView,
        onChanged: _changeSelectedView,
        showAiSummary: _canUseAi,
      ),
      const SizedBox(height: ProductMetrics.inlineGap),
      if (_selectedView == RecordContentView.timeline)
        _TimelineTextHeader(
          projection: timelineProjection,
          preference: _timelineTextPreference,
          suppressProcessingStatus: _hasProcessingNotice,
          onChanged: _changeTimelineTextPreference,
        )
      else if (_selectedView == RecordContentView.fullText)
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.continuousTranscript,
                style: context.productSectionTitle,
              ),
            ),
            if (totalCount > 0)
              Text(
                l10n.segments((totalCount).toString()),
                style: TextStyle(color: context.productColors.onSurfaceVariant),
              ),
          ],
        ),
      if (_selectedView == RecordContentView.fullText &&
          !_usesCloudFullText &&
          _transcriptionPhase != TranscriptionPhase.incomplete)
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton.icon(
            key: const Key('fulltext-refine-action'),
            onPressed: _canRefine ? _startManualRefinement : null,
            icon: const Icon(Icons.auto_awesome_outlined, size: 18),
            label: Text(_refineLabel),
          ),
        ),
      if (_selectedView != RecordContentView.aiSummary)
        const SizedBox(height: 12),
      if (_selectedView == RecordContentView.aiSummary)
        SessionAiSummaryPane(
          recordingStartedAt: _session.startedAt,
          onFirstSummarySaved: _firstSummaryHandler(
            widget.coordinator,
            _session,
          ),
          key: ValueKey('ai-summary-${_session.sessionId}'),
          sessionId: _session.sessionId,
          services: _aiServices,
          store: _aiDocumentStore,
          engine: _aiEngine,
          onPlay: _canPlaySummary ? _playSummary : null,
          loadSource: _loadAiSource,
          recordingTitle: _session.title,
          sourceVersion: (
            _session.hasConfirmedGaps,
            _controller.timeline,
            _controller.fullTextRefinement.document?.createdAt,
            _controller.fullTextRefinement.document?.fullText,
            _controller.speakerDiarization.document?.createdAt,
            _controller.speakerDiarization.document?.editRevision,
          ),
          onBusyChanged: (busy) {
            if (mounted && _aiSummaryBusy != busy) {
              setState(() => _aiSummaryBusy = busy);
            }
          },
        )
      else if (_selectedView == RecordContentView.fullText)
        RefinedTranscriptFullText(
          snapshot: _controller.fullTextRefinement,
          headerOnly: virtualFullText,
          fallbackItems: transcripts,
          showStatus: false,
          textBuilder: (text) => SearchableFullText(
            key: _fullTextContentKey,
            text: _displayFullText.text,
            query: _searchOpen ? _searchQuery : '',
            activeRange: _searchOpen ? _activeSearchHit?.range : null,
          ),
        )
      else if (timelineProjection.items.isEmpty)
        const _EmptyTimeline(),
    ];
    final more =
        _selectedView != RecordContentView.aiSummary && count < totalCount
        ? OutlinedButton(
            key: const Key('load-more-product-timeline'),
            onPressed: () => setState(() => _visibleCount += _pageSize),
            child: Text(
              l10n.loadMoreRemaining(
                (totalCount - count).toString(),
                (_selectedView == RecordContentView.timeline
                        ? l10n.items625
                        : l10n.segments626)
                    .toString(),
              ),
            ),
          )
        : null;
    final rowCount = _selectedView == RecordContentView.timeline ? count : 0;
    final childCount = children.length + rowCount + (more == null ? 0 : 1);
    Widget childAt(int position) {
      if (position < children.length) return children[position];
      final index = position - children.length;
      if (index == rowCount) return more!;
      final turn = _turns[index];
      final displayItem = turn.first;
      // A verified passage may share one reading turn or span several.
      // Keep each visible turn's own play target and highlight all its parts.
      final cited = !_searchOpen
          ? _citedPassage?.items.where(
              (part) => turn.items.any(
                (item) =>
                    item.source.playbackId == part.source.playbackId &&
                    item.displayText == part.displayText,
              ),
            )
          : null;
      final first = cited?.firstOrNull;
      final actionItem = first?.source ?? displayItem.source;
      SearchTextRange? citationRange;
      if (first != null) {
        SearchTextRange range(TimelineDisplayItem item) => turn.rangeFor(
          item.source.playbackId,
          SearchTextRange(0, item.displayText.length),
        )!;
        citationRange = SearchTextRange(
          range(first).start,
          range(cited!.last).end,
        );
      }
      final repairingGap =
          postRun?.gap != null &&
          postRun!.gap == transcriptionGapRange(actionItem);
      return KeyedSubtree(
        key: _timelineItemKey(displayItem.source.playbackId),
        child: ProductTimelineRow(
          item: actionItem,
          isFirst: index == 0,
          isLast: index == count - 1,
          displayText: turn.text,
          repairingGap: repairingGap,
          gapControls: pendingGapIds.contains(actionItem.playbackId)
              ? _gapControls(actionItem, repairingGap ? postRun : null)
              : null,
          citationRange: citationRange,
          transcriptTextKey: _timelineTextKeys.putIfAbsent(
            displayItem.source.playbackId,
            GlobalKey.new,
          ),
          searchQuery: _searchOpen ? _searchQuery : '',
          activeSearchRange: _searchOpen
              ? turn.rangeFor(
                  _activeSearchHit?.playbackItem?.playbackId,
                  _activeSearchHit?.range,
                )
              : null,
          selected: turn.contains(_controller.currentPlaybackItemId),
          playing: _controller.playback.isPlaying,
          canPlay: _controller.canPlay && !_controller.playbackBusy,
          onPlay: () => _play(
            actionItem,
            citationSample: first != null && first == _citedSegment
                ? _citedPassage?.sample
                : null,
          ),
          onOpenImage:
              displayItem.source.isImage && displayItem.source.isCommitted
              ? () => _openImage(displayItem.source)
              : null,
          speakerLabel: turn.speakerLabel,
        ),
      );
    }

    final storageKey = PageStorageKey(
      'detail-${_session.sessionId}-${_selectedView.name}',
    );
    final citedId = _citedSegment?.source.playbackId;
    if (_centerOnCitation &&
        _selectedView == RecordContentView.timeline &&
        citedId != null) {
      final turnIndex = _turns.indexWhere((turn) => turn.contains(citedId));
      if (turnIndex >= 0 && turnIndex < rowCount) {
        final at = children.length + turnIndex;
        // Build around a deep link immediately, even thousands of rows in.
        // Preceding rows remain available by scrolling towards the beginning.
        const centerKey = ValueKey('citation-timeline-center');
        return KeyedSubtree(
          key: const Key('product-session-detail'),
          child: SizedBox(
            key: _listKey,
            child: CustomScrollView(
              key: storageKey,
              controller: _timelineScrollController,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              center: centerKey,
              anchor: 0.2,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
                  sliver: SliverList.builder(
                    itemCount: at,
                    itemBuilder: (_, index) => childAt(at - 1 - index),
                  ),
                ),
                SliverPadding(
                  key: centerKey,
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
                  sliver: SliverList.builder(
                    itemCount: childCount - at,
                    itemBuilder: (_, index) => childAt(at + index),
                  ),
                ),
              ],
            ),
          ),
        );
      }
    }
    return KeyedSubtree(
      key: const Key('product-session-detail'),
      child: SizedBox(
        key: _listKey,
        child: virtualFullText
            ? VirtualFullText(
                key: _virtualFullTextKey,
                storageKey: storageKey,
                text: _displayFullText.text,
                attachments: _fullTextAttachments,
                speakerLabels: _fullTextSpeakerLabels,
                onOpenImage: _openImage,
                onPlay: _controller.canPlay && !_controller.playbackBusy
                    ? _play
                    : null,
                onTimeline: (item) {
                  _changeSelectedView(RecordContentView.timeline);
                  _scheduleRevealPlaybackItem(
                    item.playbackId,
                    forceAlignment: true,
                    forNavigation: true,
                  );
                },
                query: _searchOpen ? _searchQuery : '',
                activeRange: _searchOpen ? _activeSearchHit?.range : null,
                controller: _fullTextScrollController,
                header: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              )
            : ListView(
                key: storageKey,
                controller: _scrollController,
                physics: _selectedView == RecordContentView.aiSummary
                    ? _SummaryScrollPhysics(() => _streamLayout)
                    : null,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 32),
                children: List.generate(childCount, childAt),
              ),
      ),
    );
  }

  SpeakerDiarizationDocument? get _currentSpeakers {
    final doc = _controller.speakerDiarization.document;
    if (doc == null ||
        doc.sessionId != _session.sessionId ||
        doc.sampleRate != 16000) {
      return null;
    }
    return doc;
  }

  void _updateTimelineTurns(TimelineDisplayProjection projection) {
    if (identical(_turnSources, _controller.timeline) &&
        identical(_turnRefinement, _controller.fullTextRefinement) &&
        identical(_turnSpeakers, _controller.speakerDiarization.document) &&
        _turnPreference == _timelineTextPreference) {
      return;
    }
    _turnSources = _controller.timeline;
    _turnRefinement = _controller.fullTextRefinement;
    _turnSpeakers = _controller.speakerDiarization.document;
    _turnPreference = _timelineTextPreference;
    _turns = groupTimelineTurns(
      readingTimeline(projection.items, (row) => row.source),
      speakers: _currentSpeakers,
    );
    _turnByItem.clear();
    for (final turn in _turns) {
      for (final item in turn.items) {
        _turnByItem[item.source.playbackId] = turn;
      }
    }
  }

  String _turnId(String id) => _turnByItem[id]?.first.source.playbackId ?? id;
  GlobalKey _timelineItemKey(String id) =>
      _timelineItemKeys.putIfAbsent(_turnId(id), GlobalKey.new);
  GlobalKey? _mountedTimelineKey(String id) => _timelineItemKeys[_turnId(id)];

  Rect? _turnTextRect(String id, {required bool forSearch}) {
    final turn = _turnByItem[id];
    if (turn == null) return null;
    final range = forSearch
        ? turn.rangeFor(id, _activeSearchHit?.range)
        : turn.rangeFor(id, const SearchTextRange(0, 1));
    if (range == null) return null;
    final root = _timelineTextKeys[_turnId(id)]?.currentContext
        ?.findRenderObject();
    RenderParagraph? paragraph;
    void visit(RenderObject object) {
      if (object is RenderParagraph) {
        paragraph = object;
      } else if (paragraph == null) {
        object.visitChildren(visit);
      }
    }

    if (root == null || !root.attached) return null;
    visit(root);
    final render = paragraph;
    if (render == null) return null;
    final boxes = render.getBoxesForSelection(
      TextSelection(baseOffset: range.start, extentOffset: range.end),
    );
    return boxes.isEmpty
        ? null
        : boxes.first.toRect().shift(render.localToGlobal(Offset.zero));
  }

  Future<void> _editSpeaker(
    String speakerId, {
    bool chooseSpeaker = false,
  }) async {
    final document = _controller.speakerDiarization.document;
    if (document == null || _controller.speakerDiarizationBusy) return;
    final canPreview =
        _controller.canPlay &&
        _currentSpeakers != null &&
        (_session.durationSamples == 0 ||
            document.sourceAudioSamples == _session.durationSamples);
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => SpeakerEditorSheet(
          document: document,
          speakerId: speakerId,
          chooseSpeaker: chooseSpeaker,
          onPreview: canPreview ? _controller.auditionSpeaker : null,
          onStopPreview: _controller.stopSpeakerPreview,
          onSave: (edit) async {
            final saved = await _controller.editSpeakers(document, edit);
            return saved
                ? null
                : _controller.speakerEditError?.message ??
                      l10n.resultsAreBeingProcessedReopenThemShortly;
          },
        ),
      );
    } finally {
      _controller.stopSpeakerPreview();
    }
  }

  Widget _gapControls(TimelineItem item, PostTranscriptionRun? run) {
    final end = item.payload['toSample'] as int;
    if (run != null) {
      return AnimatedBuilder(
        animation: run,
        builder: (_, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: ProductMetrics.inlineGap),
            LinearProgressIndicator(
              value: run.progress > 0 ? run.progress : null,
            ),
            TextButton(
              onPressed: run.cancelled || run.committing ? null : run.cancel,
              child: Text(l10n.cancelPostTranscription),
            ),
          ],
        ),
      );
    }
    final issue = widget.gateway.gapRepairs?.issue(_session.sessionId, (
      start: item.sampleOffset,
      end: end,
    ));
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (issue == PostTranscriptionIssue.noGapSpeech ||
            issue == PostTranscriptionIssue.missingModel)
          Text(
            issue == PostTranscriptionIssue.noGapSpeech
                ? l10n.gapNoSpeech
                : l10n.postMissingModel,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        TextButton.icon(
          key: ValueKey('fill-gap-${item.playbackId}'),
          onPressed: _canRefine
              ? () => _startManualRefinement(gap: item)
              : null,
          icon: const Icon(Icons.subtitles_outlined, size: 18),
          label: Text(l10n.fillTranscriptGap),
        ),
        TextButton.icon(
          onPressed: _controller.canPlay && !_controller.playbackBusy
              ? () => _play(item)
              : null,
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          label: Text(l10n.tapToListen),
        ),
      ],
    );
  }

  Future<void> _startManualRefinement({TimelineItem? gap}) async {
    if (!_canRefine) return;
    final force = _controller.fullTextRefinement.document != null;
    await widget.postPreference?.initialize();
    if (!mounted || !_canRefine) return;
    var language = widget.postPreference?.value ?? PostLanguage.auto;
    final missing =
        widget.modelManager != null &&
        widget.modelManager!.snapshot
                .stateFor(senseVoiceRefinementModelId)
                ?.installed !=
            true;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, change) => AlertDialog(
          title: Text(gap == null ? _refineLabel : l10n.fillTranscriptGap),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (gap == null) ...[
                  Text(
                    l10n.localPostTranscription,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 12),
                ] else ...[
                  Text(
                    transcriptionGapLabel(
                      gap.sampleOffset,
                      gap.payload['toSample'] as int,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(l10n.fillTranscriptGapHint),
                  const SizedBox(height: 12),
                ],
                if (missing)
                  Text(l10n.postModelMissing)
                else ...[
                  DropdownButtonFormField<PostLanguage>(
                    initialValue: language,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: l10n.transcriptionLanguage,
                    ),
                    items: [
                      for (final value in PostLanguage.values)
                        DropdownMenuItem(
                          value: value,
                          child: Text(value.label),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) change(() => language = value);
                    },
                  ),
                  if (gap == null) ...[
                    const SizedBox(height: 12),
                    Text(
                      '${l10n.manualRefinementExplanation}${_session.durationMs > 30 * 60 * 1000 ? "\n\n${l10n.manualRefinementLongRecording}" : ""}',
                    ),
                  ],
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              key: ValueKey(
                gap == null
                    ? 'confirm-fulltext-refinement'
                    : 'confirm-gap-repair',
              ),
              onPressed: () =>
                  Navigator.pop(context, missing ? 'models' : 'start'),
              child: Text(
                missing
                    ? l10n.transcriptionModel
                    : gap == null
                    ? l10n.manualRefinementConfirm
                    : l10n.gapStartRepair,
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'models') {
      await _openModelsAndRefresh();
      return;
    }
    if (!_canRefine) return;
    setState(() => _manualRefinementBusy = true);
    try {
      final job = widget.gateway.refineFullText(
        sessionId: _session.sessionId,
        directory: _session.directory,
        forceRebuild: gap == null && force,
        run: gap == null
            ? PostTranscriptionRun(language)
            : PostTranscriptionRun.forGap(
                language,
                gap.sampleOffset,
                gap.payload['toSample'] as int,
              ),
      );
      _syncTranscriptionPolling();
      setState(() {});
      await job;
      if (mounted && gap != null) {
        await widget.coordinator.refreshSessions();
      } else if (mounted && _session.transcriptCount == 0) {
        _changeSelectedView(RecordContentView.fullText);
      }
    } catch (error) {
      if (mounted && (gap == null || error is! PostTranscriptionCancelled)) {
        final message = postTranscriptionMessage(error, gap: gap != null);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) {
        await _controller.refreshContent();
        if (mounted) setState(() => _manualRefinementBusy = false);
      }
    }
  }

  Future<void> _showSpeakerAnalysis() => showSessionSpeakerAnalysis(
    context,
    controller: _controller,
    activity: widget.coordinator,
    canAnalyze: () =>
        _controller.canPlay &&
        !widget.coordinator.hasActiveCapture &&
        !widget.coordinator.isBusy &&
        !widget.coordinator.isModelOperationActive &&
        !widget.gateway.isTranscriptionFinishing(_session.sessionId),
    onEdit: _editSpeaker,
    onInstall: widget.onOpenModels == null ? null : _openModelsAndRefresh,
  );

  Future<void> _openModelsAndRefresh() async {
    await widget.onOpenModels?.call();
    if (mounted) await _controller.refreshSpeakerDiarization();
  }

  RecordSearchHit? get _activeSearchHit =>
      _activeSearchIndex >= 0 && _activeSearchIndex < _searchHits.length
      ? _searchHits[_activeSearchIndex]
      : null;

  List<RecordSearchHit> _searchCurrentView(
    TimelineDisplayProjection projection,
  ) {
    if (_selectedView == RecordContentView.aiSummary) return const [];
    if (_selectedView == RecordContentView.timeline) {
      return searchTimeline(projection, _searchQuery).toList(growable: false);
    }
    return _displayFullText.search(_searchQuery);
  }

  FullTextSearchDocument get _displayFullText {
    if (_fullTextDocument == null ||
        !identical(_fullTextSources, _controller.timeline) ||
        !identical(_fullTextRefinementSource, _controller.fullTextRefinement) ||
        !identical(
          _fullTextSpeakerSource,
          _controller.speakerDiarization.document,
        )) {
      _fullTextSources = _controller.timeline;
      _fullTextRefinementSource = _controller.fullTextRefinement;
      _fullTextSpeakerSource = _controller.speakerDiarization.document;
      final reading = composeFullTextReadingDocument(
        projectFullTextForSearch(
          sessionId: _session.sessionId,
          timeline: _controller.timeline,
          refinement: _controller.fullTextRefinement,
        ),
        _controller.timeline,
      );
      final refined = _controller.fullTextRefinement.document;
      final speakers = _currentSpeakers;
      _fullTextSpeakerLabels = fullTextSpeakerLabels(
        reading.search,
        refined == null ||
                refined.fullText.trim().isEmpty ||
                refined.sourceAudioSamples == speakers?.sourceAudioSamples
            ? speakers
            : null,
      );
      _fullTextDocument = reading.search;
      _fullTextAttachments = reading.attachments;
    }
    return _fullTextDocument!;
  }

  void _toggleSearch() {
    setState(() {
      _initialCitationPending = false;
      _searchOpen = !_searchOpen;
      _initialSearchApplied = true;
      _playbackRevealGeneration += 1;
    });
    if (!_searchOpen) {
      _searchFocusNode.unfocus();
      return;
    }
    _refreshSearchHits(_controller.projection(_timelineTextPreference));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchOpen) _searchFocusNode.requestFocus();
    });
  }

  void _changeSearchQuery(String query) {
    setState(() {
      _initialSearchApplied = true;
      _searchQuery = query;
      _searchNotice = null;
      _searchSelections.clear();
      _searchHits = _searchCurrentView(
        _controller.projection(_timelineTextPreference),
      );
      _activeSearchIndex = _searchHits.isEmpty ? -1 : 0;
      _playbackRevealGeneration += 1;
    });
    if (_activeSearchHit != null) _selectSearchHit(0);
  }

  void _refreshSearchHits(TimelineDisplayProjection projection) {
    if (!_searchOpen) return;
    final changed =
        !identical(_lastSearchTimeline, _controller.timeline) ||
        !identical(_lastSearchRefinement, _controller.fullTextRefinement) ||
        !identical(
          _lastSearchSpeakers,
          _controller.speakerDiarization.document,
        ) ||
        _lastSearchPreference != _timelineTextPreference ||
        _lastSearchView != _selectedView;
    if (changed) {
      final previous = _searchSelections[_selectedView];
      _lastSearchTimeline = _controller.timeline;
      _lastSearchRefinement = _controller.fullTextRefinement;
      _lastSearchSpeakers = _controller.speakerDiarization.document;
      _lastSearchPreference = _timelineTextPreference;
      _lastSearchView = _selectedView;
      _searchHits = _searchCurrentView(projection);
      var retained = _searchHits.indexWhere(
        (hit) => hit.identity == previous?.identity,
      );
      if (retained < 0 && previous?.playbackItem != null) {
        retained = _searchHits.indexWhere(
          (hit) =>
              hit.playbackItem?.playbackId ==
              previous!.playbackItem!.playbackId,
        );
      }
      _activeSearchIndex = retained >= 0
          ? retained
          : _searchHits.isEmpty
          ? -1
          : 0;
      _searchSelections[_selectedView] = _activeSearchHit;
    }
    final target = widget.initialSearchTarget;
    if (target != null &&
        !_initialSearchApplied &&
        !_controller.loadingTimeline &&
        !_controller.loadingFullTextRefinement) {
      _initialSearchApplied = true;
      var index = _searchHits.indexWhere(
        (hit) =>
            hit.playbackItem?.playbackId == target.playbackId &&
            hit.range.start == target.matchStart,
      );
      if (index < 0 && target.playbackId != null) {
        index = _searchHits.indexWhere(
          (hit) => hit.playbackItem?.playbackId == target.playbackId,
        );
      }
      target.onRevalidated?.call(index < 0 ? null : _searchHits[index]);
      if (index >= 0) {
        _selectSearchHit(index);
      } else {
        _searchNotice = l10n.textChangedOrCouldNotBeRead;
      }
    }
  }

  void _navigateSearchHit(int index) {
    _searchFocusNode.unfocus();
    _selectSearchHit(index);
  }

  void _selectSearchHit(int index) {
    if (_searchHits.isEmpty) return;
    setState(() {
      _activeSearchIndex = index % _searchHits.length;
      _searchSelections[_selectedView] = _activeSearchHit;
      _followPlaybackPosition = false;
    });
    if (_selectedView == RecordContentView.fullText) {
      _scheduleRevealFullTextMatch();
      return;
    }
    _scheduleRevealPlaybackItem(
      _activeSearchHit!.playbackItem!.playbackId,
      forceAlignment: true,
      forSearch: true,
    );
  }

  bool get _showsReturnToPlayback =>
      _selectedView == RecordContentView.timeline &&
      !_followPlaybackPosition &&
      _controller.currentPlaybackItemId != null &&
      _controller.playback.isPrepared;

  bool _handleDetailScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _initialCitationPending = false;
      _initialSearchApplied = true;
      _playbackRevealGeneration += 1;
    }
    if (_selectedView != RecordContentView.timeline ||
        _controller.currentPlaybackItemId == null ||
        !_controller.playback.isPrepared) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null &&
        _followPlaybackPosition) {
      _playbackRevealGeneration += 1;
      setState(() => _followPlaybackPosition = false);
    }
    return false;
  }

  void _changeSelectedView(RecordContentView view) {
    if (view == _selectedView) return;
    _initialCitationPending = false;
    if (_searchOpen) _searchSelections[_selectedView] = _activeSearchHit;
    _searchFocusNode.unfocus();
    setState(() {
      _selectedView = view;
      if (view == RecordContentView.aiSummary) {
        _searchOpen = false;
        _searchHits = const [];
        _activeSearchIndex = -1;
      }
      _initialSearchApplied = true;
      _playbackRevealGeneration += 1;
      _followPlaybackPosition = false;
      _searchNotice = null;
    });
    if (view == RecordContentView.aiSummary) return;
    _refreshSearchHits(_controller.projection(_timelineTextPreference));
  }

  void _returnToPlaybackPosition() {
    final current = _controller.currentPlaybackItemId;
    if (current == null) return;
    setState(() => _followPlaybackPosition = true);
    _scheduleRevealPlaybackItem(current, forceAlignment: true);
  }

  void _scheduleRevealFullTextMatch() {
    final range = _activeSearchHit?.range;
    if (range == null) return;
    _revealFullTextMatchAfterBuild(range, ++_playbackRevealGeneration);
  }

  void _revealFullTextMatchAfterBuild(
    SearchTextRange range,
    int generation, {
    int attempt = 0,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_searchOpen ||
          _selectedView != RecordContentView.fullText ||
          generation != _playbackRevealGeneration ||
          !_fullTextScrollController.hasClients) {
        return;
      }
      final position = _fullTextScrollController.position;
      final virtualReader = _virtualFullTextKey.currentState;
      final rect =
          virtualReader?.matchRect(range) ??
          _fullTextContentKey.currentState?.matchRect(range);
      if (rect == null) {
        if (attempt >= 40) return;
        final next =
            (virtualReader?.estimateOffset(range) ??
                    (position.pixels + position.viewportDimension * 0.8))
                .clamp(position.minScrollExtent, position.maxScrollExtent);
        if ((next - position.pixels).abs() < 1) return;
        _fullTextScrollController.jumpTo(next.toDouble());
        _revealFullTextMatchAfterBuild(range, generation, attempt: attempt + 1);
        return;
      }
      final viewport =
          _fullTextListKey.currentContext?.findRenderObject() as RenderBox?;
      if (viewport == null || !viewport.attached) return;
      final viewportTop = viewport.localToGlobal(Offset.zero).dy;
      final target =
          (position.pixels +
                  rect.top -
                  viewportTop -
                  position.viewportDimension * 0.3)
              .clamp(position.minScrollExtent, position.maxScrollExtent);
      unawaited(
        _fullTextScrollController.position.moveTo(
          target.toDouble(),
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  void _scheduleRevealPlaybackItem(
    String playbackId, {
    bool forceAlignment = false,
    bool forSearch = false,
    bool forNavigation = false,
  }) {
    if (_selectedView != RecordContentView.timeline) return;
    final groupIndex = _turns.indexWhere((turn) => turn.contains(playbackId));
    final itemIndex = groupIndex >= 0
        ? groupIndex
        : _controller.timeline.indexWhere(
            (item) => item.playbackId == playbackId,
          );
    if (itemIndex < 0) return;
    final requiredCount =
        ((itemIndex + 1 + _pageSize - 1) ~/ _pageSize) * _pageSize;
    if (requiredCount > _visibleCount && mounted) {
      setState(() => _visibleCount = requiredCount);
    }
    final generation = ++_playbackRevealGeneration;
    _revealPlaybackItemAfterBuild(
      playbackId,
      itemIndex: itemIndex,
      generation: generation,
      forceAlignment: forceAlignment,
      forSearch: forSearch,
      forNavigation: forNavigation,
    );
  }

  void _revealPlaybackItemAfterBuild(
    String playbackId, {
    required int itemIndex,
    required int generation,
    required bool forceAlignment,
    required bool forSearch,
    required bool forNavigation,
    int attempt = 0,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _playbackRevealGeneration ||
          (!forSearch && !forNavigation && !_followPlaybackPosition) ||
          (forSearch && !_searchOpen) ||
          _selectedView != RecordContentView.timeline) {
        return;
      }
      final itemContext = _mountedTimelineKey(playbackId)?.currentContext;
      if (itemContext == null) {
        if (!_scrollController.hasClients || attempt > _turns.length + 4) {
          return;
        }
        final mountedIndexes = <int>[];
        for (var index = 0; index < _turns.length; index += 1) {
          final id = _turns[index].first.source.playbackId;
          if (_mountedTimelineKey(id)?.currentContext != null) {
            mountedIndexes.add(index);
          }
        }
        final moveForward =
            mountedIndexes.isEmpty || itemIndex > mountedIndexes.last;
        final position = _scrollController.position;
        final step = position.viewportDimension * 0.8;
        final target = (position.pixels + (moveForward ? step : -step)).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((target - position.pixels).abs() < 1) return;
        unawaited(
          _scrollController.position
              .moveTo(
                target.toDouble(),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 120),
                curve: Curves.easeOutCubic,
              )
              .then((_) {
                if (!mounted || generation != _playbackRevealGeneration) {
                  return;
                }
                _revealPlaybackItemAfterBuild(
                  playbackId,
                  itemIndex: itemIndex,
                  generation: generation,
                  forceAlignment: forceAlignment,
                  forSearch: forSearch,
                  forNavigation: forNavigation,
                  attempt: attempt + 1,
                );
              }),
        );
        return;
      }
      final viewport =
          _listKey.currentContext?.findRenderObject() as RenderBox?;
      final box = itemContext.findRenderObject() as RenderBox?;
      if (viewport == null ||
          box == null ||
          !viewport.attached ||
          !box.attached) {
        return;
      }
      final viewportTop = viewport.localToGlobal(Offset.zero).dy;
      final viewportBottom = viewportTop + viewport.size.height;
      final textRect = _turnTextRect(playbackId, forSearch: forSearch);
      final itemTop = textRect?.top ?? box.localToGlobal(Offset.zero).dy;
      final itemBottom = textRect?.bottom ?? itemTop + box.size.height;
      final fullyVisible =
          itemTop >= viewportTop + 8 && itemBottom <= viewportBottom - 8;
      if (fullyVisible && !forceAlignment) return;
      if (textRect != null) {
        final position = _scrollController.position;
        final target =
            (position.pixels +
                    itemTop -
                    viewportTop -
                    position.viewportDimension * 0.3)
                .clamp(position.minScrollExtent, position.maxScrollExtent);
        unawaited(
          _scrollController.position.moveTo(
            target.toDouble(),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          ),
        );
        return;
      }
      unawaited(
        Scrollable.ensureVisible(
          itemContext,
          alignment: 0.3,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  _VisibleTimelineAnchor? _captureVisibleAnchor() {
    if (_selectedView != RecordContentView.timeline ||
        !_scrollController.hasClients) {
      return null;
    }
    final viewport = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached) return null;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    final viewportBottom = viewportTop + viewport.size.height;
    _VisibleTimelineAnchor? fallback;
    for (final item in _controller.timeline) {
      final key = _mountedTimelineKey(item.playbackId);
      final box = key?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      if (bottom > viewportTop && top < viewportBottom) {
        // Track the original fragment's text, since regrouping can remove its
        // standalone card or put earlier fragments above it in the same card.
        final textRect = _turnTextRect(item.playbackId, forSearch: false);
        final anchorTop = textRect?.top ?? top;
        final anchorBottom = textRect?.bottom ?? bottom;
        final anchor = _VisibleTimelineAnchor(
          item.playbackId,
          anchorTop - viewportTop,
        );
        fallback ??= anchor;
        if (anchorBottom > viewportTop && anchorTop < viewportBottom) {
          return anchor;
        }
      }
    }
    return fallback;
  }

  void _restoreVisibleAnchorAfterBuild(
    _VisibleTimelineAnchor? anchor, {
    int attempt = 0,
  }) {
    if (anchor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _selectedView != RecordContentView.timeline ||
          !_timelineScrollController.hasClients) {
        return;
      }
      final groupIndex = _turns.indexWhere(
        (turn) => turn.contains(anchor.playbackId),
      );
      if (groupIndex >= _visibleCount) {
        setState(
          () => _visibleCount = ((groupIndex ~/ _pageSize) + 1) * _pageSize,
        );
        _restoreVisibleAnchorAfterBuild(anchor);
        return;
      }
      final viewport =
          _listKey.currentContext?.findRenderObject() as RenderBox?;
      final box =
          _mountedTimelineKey(
                anchor.playbackId,
              )?.currentContext?.findRenderObject()
              as RenderBox?;
      if (viewport == null || !viewport.attached) return;
      if (box == null || !box.attached) {
        // A large regroup can move the source outside ListView's mounted
        // children. Materialize its group before restoring the text position.
        if (groupIndex < 0 || attempt > _controller.timeline.length * 2) return;
        final mountedIndexes = <int>[
          for (var i = 0; i < _turns.length; i++)
            if (_mountedTimelineKey(
                  _turns[i].first.source.playbackId,
                )?.currentContext !=
                null)
              i,
        ];
        final forward =
            mountedIndexes.isEmpty || groupIndex > mountedIndexes.last;
        final position = _scrollController.position;
        final target =
            (position.pixels +
                    (forward ? 1 : -1) * position.viewportDimension * 0.8)
                .clamp(position.minScrollExtent, position.maxScrollExtent);
        if ((target - position.pixels).abs() < 1) return;
        _scrollController.jumpTo(target.toDouble());
        _restoreVisibleAnchorAfterBuild(anchor, attempt: attempt + 1);
        return;
      }
      final viewportTop = viewport.localToGlobal(Offset.zero).dy;
      final textRect = _turnTextRect(anchor.playbackId, forSearch: false);
      final currentTop =
          (textRect?.top ?? box.localToGlobal(Offset.zero).dy) - viewportTop;
      final correction = currentTop - anchor.distanceFromViewportTop;
      if (correction.abs() < 0.5) return;
      final position = _scrollController.position;
      final target = (_scrollController.offset + correction).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      _scrollController.jumpTo(target.toDouble());
    });
  }

  void _changeTimelineTextPreference(TimelineTextPreference preference) {
    if (preference == _timelineTextPreference) return;
    final anchor = _captureVisibleAnchor();
    setState(() => _timelineTextPreference = preference);
    _refreshSearchHits(_controller.projection(preference));
    _restoreVisibleAnchorAfterBuild(anchor);
  }

  Future<void> _play(TimelineItem item, {int? citationSample}) async {
    if (!_followPlaybackPosition) {
      setState(() => _followPlaybackPosition = true);
    }
    await _controller.playFrom(item, citationSample: citationSample);
    if (!mounted || _controller.playbackError == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.couldNotPlayThisPositionTryAgain)),
    );
  }

  void _openImage(TimelineItem item) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _OriginalImagePage(
          item: item,
          onPlay: () async {
            Navigator.of(context).pop();
            await _play(item);
          },
        ),
      ),
    );
  }

  Future<void> _showExportSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SafeArea(
        top: false,
        child: SessionExportSheet(controller: _controller),
      ),
    );
  }

  bool get _canEditRecord =>
      _canMutateSession &&
      !_deleting &&
      !_manualRefinementBusy &&
      !_transcriptionPhase.isProcessing &&
      !_controller.exporting &&
      !_controller.sharing &&
      !widget.coordinator.isBusy;

  PopupMenuItem<_DetailOverflowAction> _menuItem(
    _DetailOverflowAction action, {
    Key? key,
    required IconData icon,
    required String label,
    bool enabled = true,
  }) {
    final color = !enabled
        ? Theme.of(context).disabledColor
        : action == _DetailOverflowAction.delete
        ? context.productColors.error
        : context.productColors.onSurface;
    return PopupMenuItem<_DetailOverflowAction>(
      key: key,
      value: action,
      enabled: enabled,
      height: ProductMetrics.touchTarget,
      child: Row(
        children: [
          Icon(icon, size: ProductMetrics.icon, color: color),
          const SizedBox(width: ProductMetrics.itemGap),
          Flexible(
            child: Text(
              label,
              style: Theme.of(
                context,
              ).textTheme.bodyLarge?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }

  bool get _canMutateSession =>
      !_session.status.isActive && _session.status != SessionStatus.recovering;

  Future<void> _rename() async {
    final renamed = await showModalBottomSheet<SessionSummary>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _RenameSessionSheet(
        session: _session,
        coordinator: widget.coordinator,
      ),
    );
    if (renamed != null && mounted) _updateSession(renamed);
  }

  Future<void> _confirmDelete() async {
    if (_controller.exporting || _controller.sharing) return;
    final choice = await showDialog<_DeleteChoice>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.permanentlyDeleteThisRecording),
        content: Text(
          '${l10n.thisDeletesTheDatabaseOriginalAudioPhotos}\n${l10n.storageChatKept}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _DeleteChoice.cancel),
            child: Text(l10n.cancel),
          ),
          TextButton(
            key: const Key('export-before-product-delete'),
            onPressed: _session.exportAvailable
                ? () => Navigator.pop(context, _DeleteChoice.exportFirst)
                : null,
            child: Text(l10n.exportFirst),
          ),
          DialogDestructiveAction(
            key: const Key('confirm-product-delete'),
            onPressed: () => Navigator.pop(context, _DeleteChoice.delete),
            child: Text(l10n.deletePermanently),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || choice == _DeleteChoice.cancel) return;
    if (choice == _DeleteChoice.exportFirst) {
      await _controller.generateExport();
      if (mounted) await _showExportSheet();
      return;
    }
    setState(() => _deleting = true);
    try {
      if (_controller.playback.isPrepared) {
        await _controller.stopPlayback();
        if (_controller.playbackError != null) {
          throw StateError(l10n.thePlayerHasNotStoppedSafely);
        }
      }
      await widget.coordinator.deleteSession(_session);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.couldNotDeleteOriginalContentIsPreserved)),
      );
    }
  }
}

/// Keep the bottom pinned during layout itself. Post-frame jumpTo would
/// first paint the wrong offset and can interrupt a user's upward drag.
class _SummaryScrollPhysics extends ScrollPhysics {
  const _SummaryScrollPhysics(this.streaming, {super.parent});

  final bool Function() streaming;

  @override
  _SummaryScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _SummaryScrollPhysics(streaming, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    if (!isScrolling &&
        !oldPosition.outOfRange &&
        oldPosition.extentAfter < 1 &&
        newPosition.maxScrollExtent.isFinite &&
        streaming()) {
      return newPosition.maxScrollExtent;
    }
    return super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
  }
}

class _SummaryProgressBar extends StatelessWidget {
  const _SummaryProgressBar({required this.onStop});

  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: ProductMetrics.gutter,
          end: ProductMetrics.inlineGap,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final style = Theme.of(context).textTheme.bodyMedium;
            final labelWidth = TextPainter.computeWidth(
              text: TextSpan(text: strings.generating, style: style),
              textScaler: MediaQuery.textScalerOf(context),
              textDirection: Directionality.of(context),
            );
            // Favor the full action label on narrow screens and large type.
            final compact =
                labelWidth >
                (constraints.maxWidth -
                        ProductMetrics.iconSmall -
                        ProductMetrics.inlineGap) /
                    3;
            return Row(
              children: [
                SizedBox.square(
                  dimension: ProductMetrics.iconSmall,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    semanticsLabel: compact ? strings.generating : null,
                  ),
                ),
                const SizedBox(width: ProductMetrics.inlineGap),
                if (!compact) Text(strings.generating, style: style),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton.icon(
                      key: const Key('ai-stop'),
                      onPressed: onStop,
                      style: TextButton.styleFrom(
                        minimumSize: const Size.square(
                          ProductMetrics.touchTarget,
                        ),
                      ),
                      icon: const Icon(
                        Icons.stop_rounded,
                        size: ProductMetrics.icon,
                      ),
                      label: Text(strings.stopGenerating),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _VisibleTimelineAnchor {
  const _VisibleTimelineAnchor(this.playbackId, this.distanceFromViewportTop);

  final String playbackId;
  final double distanceFromViewportTop;
}

class _TimelineTextHeader extends StatelessWidget {
  const _TimelineTextHeader({
    required this.projection,
    required this.preference,
    required this.suppressProcessingStatus,
    required this.onChanged,
  });

  final TimelineDisplayProjection projection;
  final TimelineTextPreference preference;
  final bool suppressProcessingStatus;
  final ValueChanged<TimelineTextPreference> onChanged;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final status = suppressProcessingStatus
        ? null
        : projection.statusMessage(preference: preference);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (projection.canSelectRefined)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _TimelineTextLayerMenu(
              preference: preference,
              onChanged: onChanged,
            ),
          ),
        if (status != null) ...[
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Semantics(
                  liveRegion:
                      projection.availability ==
                      TimelineDisplayAvailability.processing,
                  child: Text(
                    status,
                    key: const Key('timeline-text-layer-status'),
                    style: TextStyle(
                      color: context.productColors.onSurfaceVariant,
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _TimelineTextLayerMenu extends StatelessWidget {
  const _TimelineTextLayerMenu({
    required this.preference,
    required this.onChanged,
  });

  final TimelineTextPreference preference;
  final ValueChanged<TimelineTextPreference> onChanged;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final label = preference == TimelineTextPreference.refined
        ? l10n.refinedText
        : l10n.originalTranscript;
    return Semantics(
      button: true,
      label: l10n.timelineTextLayer,
      value: label,
      child: PopupMenuButton<TimelineTextPreference>(
        key: const Key('timeline-text-layer-menu'),
        initialValue: preference,
        tooltip: l10n.switchTimelineTextLayerCurrently((label).toString()),
        onSelected: onChanged,
        itemBuilder: (context) => [
          _menuItem(
            context,
            value: TimelineTextPreference.refined,
            label: l10n.refinedText,
            selected: preference == TimelineTextPreference.refined,
            key: const Key('timeline-text-layer-refined'),
          ),
          _menuItem(
            context,
            value: TimelineTextPreference.live,
            label: l10n.originalTranscript,
            selected: preference == TimelineTextPreference.live,
            key: const Key('timeline-text-layer-live'),
          ),
        ],
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: context.productColors.primaryContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: context.productColors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.arrow_drop_down_rounded,
                color: context.productColors.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  PopupMenuItem<TimelineTextPreference> _menuItem(
    BuildContext context, {
    required TimelineTextPreference value,
    required String label,
    required bool selected,
    required Key key,
  }) => PopupMenuItem<TimelineTextPreference>(
    key: key,
    value: value,
    child: Row(
      children: [
        SizedBox(
          width: 24,
          child: selected
              ? Icon(
                  Icons.check_rounded,
                  size: 19,
                  color: context.productColors.primary,
                )
              : null,
        ),
        const SizedBox(width: 8),
        Text(label),
      ],
    ),
  );
}

enum _DeleteChoice { cancel, exportFirst, delete }

class _RenameSessionSheet extends StatefulWidget {
  const _RenameSessionSheet({required this.session, required this.coordinator});

  final SessionSummary session;
  final AppCoordinator coordinator;

  @override
  State<_RenameSessionSheet> createState() => _RenameSessionSheetState();
}

class _RenameSessionSheetState extends State<_RenameSessionSheet> {
  late final TextEditingController _textController;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.session.title);
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final title = _textController.text.trim();
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.renameRecording,
            style: Theme.of(
              context,
            ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(l10n.onlyTheDisplayNameChangesOriginalAudio),
          const SizedBox(height: 18),
          TextField(
            key: const Key('rename-product-session-input'),
            controller: _textController,
            autofocus: true,
            maxLength: 120,
            enabled: !_saving,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: l10n.recordingName,
              errorText: _error,
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('save-product-session-name'),
              onPressed: !_saving && title.isNotEmpty ? _save : null,
              child: Text(_saving ? l10n.saving : l10n.saveName),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final title = _textController.text.trim();
    if (_saving || title.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final renamed = await widget.coordinator.renameSession(
        widget.session,
        title,
      );
      if (mounted) Navigator.pop(context, renamed);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = l10n.theNameWasNotChangedYourInput;
      });
    }
  }
}

class _DeletingOverlay extends StatelessWidget {
  const _DeletingOverlay();

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Positioned.fill(
      child: ColoredBox(
        color: context.productColors.surface.withValues(alpha: 0.8),
        child: Center(
          child: Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 12),
                  Text(l10n.permanentlyDeleting),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecoveryResultBanner extends StatelessWidget {
  const _RecoveryResultBanner({
    required this.outcome,
    required this.transcriptionFailed,
  });

  final RecoveryOutcome outcome;
  final bool transcriptionFailed;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final hasGaps = outcome.hasConfirmedGaps;
    final uncertain =
        !outcome.rpoKnown || (outcome.rpoIsUpperBound && outcome.rpoMs > 0);
    final warning = hasGaps || uncertain;
    final result = hasGaps
        ? l10n.recoveryCompleteGapsConfirmed
        : uncertain
        ? l10n.recoveryCompleteRecordingEndedUnexpectedly
        : l10n.recoveryCompleteOriginalContentIsContinuous;
    final gap = !outcome.rpoKnown && !hasGaps
        ? l10n.recoveryEndingUnverified
        : !outcome.rpoKnown || (hasGaps && outcome.rpoMs == 0)
        ? l10n.theLengthOfTheUnsavedEndingIs
        : outcome.rpoIsUpperBound && outcome.rpoMs > 0
        ? l10n.theUnsavedEndingIsAtMostAbout(outcome.rpoMs.toString())
        : l10n.finalGapMs(outcome.rpoMs.toString());
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: warning
            ? context.productColors.tertiaryContainer
            : context.productColors.primaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            warning
                ? Icons.warning_amber_rounded
                : Icons.verified_user_outlined,
            color: warning
                ? context.productColors.tertiary
                : context.productColors.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              outcome.committedMs == 0 && outcome.corruptChunks > 0
                  ? l10n.recoveryNoPlayableAudio
                  : l10n.preserved(
                      result,
                      formatDuration(outcome.committedMs),
                      gap,
                      transcriptionFailed
                          ? l10n.localTranscriptionIsNotComplete
                          : '',
                    ),
              style: TextStyle(
                color: warning
                    ? context.productColors.tertiary
                    : context.productColors.primary,
                height: 1.45,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SessionHeader extends StatelessWidget {
  const _SessionHeader({required this.session, required this.refinementReady});

  final SessionSummary session;
  final bool refinementReady;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Wrap(
      spacing: ProductMetrics.inlineGap,
      runSpacing: ProductMetrics.compactGap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _HeaderMeta(label: sessionDateLabel(session)),
        _HeaderMeta(label: formatDuration(session.durationMs), tabular: true),
        if (session.recoveryGapUnconfirmed)
          _HeaderMeta(
            icon: Icons.history_rounded,
            label: l10n.recoveryInterrupted,
          )
        else if (session.showAudioGapWarning)
          _HeaderMeta(icon: Icons.warning_amber_rounded, label: l10n.hasGaps),
        if (refinementReady)
          _HeaderMeta(
            icon: Icons.check_circle_outline_rounded,
            label: l10n.refined,
          ),
      ],
    );
  }
}

class _HeaderMeta extends StatelessWidget {
  const _HeaderMeta({this.icon, required this.label, this.tabular = false});

  final IconData? icon;
  final String label;
  final bool tabular;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final color = context.productColors.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
        ],
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              fontFeatures: tabular
                  ? const [FontFeature.tabularFigures()]
                  : null,
            ),
          ),
        ),
      ],
    );
  }
}

class _CaptureSavedBanner extends StatelessWidget {
  const _CaptureSavedBanner({required this.hasGaps});

  final bool hasGaps;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Container(
      key: const Key('capture-saved-confirmation'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.productColors.primaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.check_circle_outline_rounded,
            color: context.productColors.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              hasGaps
                  ? l10n.continuousContentIsSafelySaved
                  : l10n.recordingSafelySaved,
              style: TextStyle(
                color: context.productColors.primary,
                height: 1.4,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _IntegrityWarning extends StatelessWidget {
  const _IntegrityWarning();

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: context.productColors.tertiaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: context.productColors.tertiary,
          ),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              l10n.thisRecordingHasConfirmedGapsTheTimeline,
              style: TextStyle(
                color: context.productColors.tertiary,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TranscriptionBanner extends StatelessWidget {
  final bool hasText;
  const _TranscriptionBanner({
    required this.hasText,
    required this.phase,
    required this.failed,
    required this.onRetry,
  });

  final VoidCallback? onRetry;

  final TranscriptionPhase phase;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    if (phase == TranscriptionPhase.incomplete) {
      return Semantics(
        liveRegion: true,
        child: Container(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 8, 8),
          decoration: BoxDecoration(
            color: context.productColors.tertiaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: ProductMetrics.inlineGap,
            children: [
              Text(strings.transcriptWriteIncomplete),
              TextButton(
                key: const Key('retry-incomplete-transcription'),
                onPressed: onRetry,
                child: Text(strings.transcribeRecordingAgain),
              ),
            ],
          ),
        ),
      );
    }
    final showFailure = phase == TranscriptionPhase.idle && failed;
    final message = showFailure
        ? (hasText
              ? strings.transcriptProcessingFailed
              : strings.transcriptUnavailableAfterFailure)
        : switch (phase) {
            TranscriptionPhase.transcribing =>
              strings.transcriptProcessingTranscribing,
            TranscriptionPhase.waitingForRefinement =>
              strings.transcriptProcessingWaiting,
            _ => strings.transcriptProcessingRefining,
          };
    final color = showFailure
        ? context.productColors.tertiary
        : context.productColors.primary;
    // Reserve the largest localized label's height so phase changes do not
    // move the document. This also respects the current text scale.
    final labels = [
      strings.transcriptProcessingTranscribing,
      strings.transcriptProcessingWaiting,
      strings.transcriptProcessingRefining,
      strings.transcriptProcessingFailed,
      strings.transcriptUnavailableAfterFailure,
    ];
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const Key('transcript-processing-banner'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: showFailure
              ? context.productColors.tertiaryContainer
              : context.productColors.primaryContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            SizedBox.square(
              dimension: ProductMetrics.touchTarget,
              child: showFailure
                  ? IconButton(
                      tooltip: strings.transcribeRecording,
                      onPressed: onRetry,
                      icon: Icon(Icons.refresh_rounded, color: color),
                    )
                  : const Center(
                      child: SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final style = DefaultTextStyle.of(
                    context,
                  ).style.copyWith(color: color);
                  var height = 0.0;
                  for (final label in labels) {
                    final painter = TextPainter(
                      text: TextSpan(text: label, style: style),
                      textDirection: Directionality.of(context),
                      textScaler: MediaQuery.textScalerOf(context),
                      locale: Localizations.maybeLocaleOf(context),
                    )..layout(maxWidth: constraints.maxWidth);
                    if (painter.height > height) height = painter.height;
                    painter.dispose();
                  }
                  return SizedBox(
                    height: height,
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(message, style: style),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TimelineError extends StatelessWidget {
  const _TimelineError({required this.onRetry});

  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Card(
      color: context.productColors.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Expanded(
              child: Text(l10n.couldNotRefreshTheTimelineCurrentContent),
            ),
            TextButton(
              onPressed: () => unawaited(onRetry()),
              child: Text(l10n.retry),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyTimeline extends StatelessWidget {
  const _EmptyTimeline();

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Card(
      child: Padding(
        padding: EdgeInsets.all(20),
        child: Text(l10n.noTimelineItemsAreAvailableForThis),
      ),
    );
  }
}

class _OriginalImagePage extends StatelessWidget {
  const _OriginalImagePage({required this.item, required this.onPlay});

  final TimelineItem item;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return ProductSystemBars(
      background: Colors.black,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          titleTextStyle: Theme.of(
            context,
          ).appBarTheme.titleTextStyle?.copyWith(color: Colors.white),
          title: Text(formatDuration(item.atMs)),
          actions: [
            if (MediaQuery.sizeOf(context).width <
                MediaQuery.textScalerOf(context).scale(16) * 20)
              IconButton(
                key: const Key('play-from-original-image'),
                tooltip: l10n.playFromHere,
                icon: const Icon(Icons.play_arrow_rounded),
                onPressed: onPlay,
              )
            else
              TextButton.icon(
                key: const Key('play-from-original-image'),
                onPressed: onPlay,
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(l10n.playFromHere),
              ),
          ],
        ),
        body: Center(
          child: InteractiveViewer(
            minScale: 0.8,
            maxScale: 5,
            child: item.assetPath.isEmpty
                ? const MissingOriginalPhoto(color: Colors.white70)
                : Image.file(
                    File(item.assetPath),
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) =>
                        const MissingOriginalPhoto(color: Colors.white70),
                  ),
          ),
        ),
      ),
    );
  }
}
