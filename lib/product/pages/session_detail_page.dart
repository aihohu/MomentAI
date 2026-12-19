import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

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
import '../../domain/session/session_summary.dart';
import '../../domain/speaker/speaker_diarization.dart';
import '../../domain/timeline/timeline_item.dart';
import '../../domain/timeline/transcription_gap.dart';
import '../../domain/transcript/refined_full_text.dart';
import '../../poc/poc_bridge.dart';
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
import '../widgets/playback_sound_sheet.dart';
import '../widgets/product_system_bars.dart';
import '../widgets/product_timeline_card.dart';
import '../widgets/record_content_view.dart';
import '../widgets/record_gap_notice.dart';
import '../widgets/searchable_full_text.dart';
import '../widgets/settings_navigation_row.dart';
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
  StreamSubscription<void>? _aiSubscription;
  var _aiOpen = false;
  var _openingLegacyCitation = false;
  var _aiSummaryBusy = false;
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
      _transcriptionPhase == TranscriptionPhase.idle;

  bool get _usesCloudFullText =>
      _controller.hasCloudFullText &&
      _session.status == SessionStatus.completed &&
      !_session.hasConfirmedGaps &&
      !_session.hasTranscriptionGaps;

  String get _refineLabel =>
      _controller.fullTextRefinement.document == null && !_usesCloudFullText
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
  TimelineDisplayItem? _citedSegment;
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
    _aiSubscription = _aiEngine.changes.listen((_) {
      if (mounted) setState(() {});
    });
    _session = widget.session;
    widget.coordinator.addListener(_syncSessionTitle);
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
        current.title != _session.title) {
      _updateSession(current);
    }
  }

  void _syncTranscriptionPolling() {
    final processing =
        _transcriptionPhase != TranscriptionPhase.idle ||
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
        if (gateway.transcriptionPhase(saved.sessionId) ==
                TranscriptionPhase.idle &&
            !coordinator.hasActiveCapture) {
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
    try {
      await _aiEngine.ensureLoaded();
      if ((!automatic && !mounted) ||
          coordinator.isDisposed ||
          !_aiEngine.loaded ||
          _aiEngine.busy ||
          _aiEngine.document.runs.any((r) => r.kind == AiRunKind.summary)) {
        return;
      }
      await _aiEngine.refreshCatalog();
      // A record is always saved, including when no default model is configured.
      if (_aiEngine.catalog.defaultSummaryModelId == null) return;
      final target = _aiEngine.catalog.resolve(AiRunKind.summary).configuration;
      final source = await loadSessionAiSource(
        sessionId: sessionId,
        coordinator: coordinator,
        gateway: gateway,
        expectedRecording: _session,
      );
      if (source.text.trim().isEmpty || coordinator.isDisposed) return;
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
      if (automatic && !preference.automatic) return;
      if (mounted) setState(() => _selectedView = RecordContentView.aiSummary);
      await _aiServices.runPostRecordingTask(_aiEngine, () async {
        final currentSource = await loadSessionAiSource(
          sessionId: sessionId,
          coordinator: coordinator,
          gateway: gateway,
          expectedRecording: _session,
        );
        if (currentSource.text.trim().isEmpty || _aiEngine.busy) return;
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
        if (coordinator.isDisposed ||
            (automatic && !preference.automatic) ||
            _aiEngine.document.runs.any(
              (run) => run.kind == AiRunKind.summary,
            )) {
          return;
        }
        await _aiEngine.run(request, consent: true);
        if (coordinator.isDisposed ||
            _aiEngine.saveError != null ||
            _aiEngine.dirty) {
          return;
        }
        final run = _aiEngine.document.runs.lastOrNull;
        if (run == null ||
            run.kind != AiRunKind.summary ||
            run.status != AiRunStatus.complete) {
          return;
        }
        final title =
            RecordingSummaryText.tryParse(run.text)?.suggestedTitle ?? '';
        if (title.isNotEmpty && title.characters.length <= 120) {
          final current = await coordinator.sessionRepository.getSession(
            sessionId,
          );
          if (current.title == currentSource.title &&
              current.title == defaultSessionTitle(current.startedAt)) {
            await coordinator.renameSession(current, title);
            return;
          }
        }
        await coordinator.refreshSessions();
      });
    } catch (error) {
      _showPostAiError(error);
    }
  }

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
    final matches = sourceProjection.items.where(
      (item) =>
          citation.sessionId == _session.sessionId &&
          canCiteTimelineItem(_session, _controller.fullTextRefinement, item) &&
          citation.matchesSegment(
            segmentId: item.source.playbackId,
            startSample: item.source.sampleOffset,
            text: item.displayText,
          ),
    );
    _citedSegment = matches.singleOrNull;
    final segment = _citedSegment;
    if (!_initialCitationPending || segment == null) return;
    _initialCitationPending = false;
    _centerOnCitation = true;
    _updateTimelineTurns(projection);
    _controller.cueCitationAtSample(segment.source.sampleOffset);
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
                ],
              ),
            ),
            bottomNavigationBar: _PlaybackBar(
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
      if (_showSavedConfirmation) ...[
        const SizedBox(height: 12),
        _CaptureSavedBanner(
          hasGaps:
              _session.hasConfirmedGaps ||
              _session.status == SessionStatus.completedWithGaps,
        ),
      ],
      if (_session.hasConfirmedGaps ||
          _session.status == SessionStatus.completedWithGaps) ...[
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
      if (_hasProcessingNotice) ...[
        const SizedBox(height: 12),
        _TranscriptionBanner(
          phase: _transcriptionPhase,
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
      if (_selectedView == RecordContentView.fullText && !_usesCloudFullText)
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
          defaultRecordingTitle: defaultSessionTitle(_session.startedAt),
          key: ValueKey('ai-summary-${_session.sessionId}'),
          sessionId: _session.sessionId,
          services: _aiServices,
          store: _aiDocumentStore,
          engine: _aiEngine,
          loadSource: _loadAiSource,
          sourceVersion: (
            _session.title,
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
      final cited = _citedSegment;
      final showsCitation =
          !_searchOpen &&
          cited != null &&
          turn.items.any(
            (item) =>
                item.source.playbackId == cited.source.playbackId &&
                item.displayText == cited.displayText,
          );
      final actionItem = showsCitation ? cited.source : displayItem.source;
      return KeyedSubtree(
        key: _timelineItemKey(displayItem.source.playbackId),
        child: ProductTimelineRow(
          item: actionItem,
          isFirst: index == 0,
          isLast: index == count - 1,
          displayText: turn.text,
          gapControls: pendingGapIds.contains(actionItem.playbackId)
              ? _gapControls(actionItem, postRun)
              : null,
          citationRange: showsCitation
              ? turn.rangeFor(
                  cited.source.playbackId,
                  SearchTextRange(0, cited.displayText.length),
                )
              : null,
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
          onPlay: () => _play(actionItem),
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
    _turns = groupTimelineTurns(projection.items, speakers: _currentSpeakers);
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
                : _controller.speakerEditError ??
                      l10n.resultsAreBeingProcessedReopenThemShortly;
          },
        ),
      );
    } finally {
      _controller.stopSpeakerPreview();
    }
  }

  Future<void> _undoSpeakerEdit() async {
    final document = _controller.speakerDiarization.document;
    if (document != null) {
      await _controller.editSpeakers(document, const SpeakerEdit.undo());
    }
  }

  Future<void> _confirmDeleteSpeakerResult() async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.deleteSpeakerAnalysisResults),
        content: Text(l10n.analysisLabelsNamesMergesAndUndoHistory),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          DialogDestructiveAction(
            key: const Key('confirm-delete-speaker-result'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.deleteResults),
          ),
        ],
      ),
    );
    if (approved == true) await _controller.deleteSpeakerDiarization();
  }

  Widget _gapControls(TimelineItem item, PostTranscriptionRun? run) {
    final end = item.payload['toSample'] as int;
    if (run != null &&
        run.gapStartSample == item.sampleOffset &&
        run.gapEndSample == end) {
      return AnimatedBuilder(
        animation: run,
        builder: (_, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.gapTranscribing),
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
    return Wrap(
      children: [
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
    try {
      await job;
      if (mounted && gap != null) {
        await widget.coordinator.refreshSessions();
      } else if (mounted && _session.transcriptCount == 0) {
        _changeSelectedView(RecordContentView.fullText);
      }
    } catch (error) {
      if (mounted && (gap == null || error is! PostTranscriptionCancelled)) {
        final message = error is StateError ? error.message : error.toString();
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

  Future<void> _showSpeakerAnalysis() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: ListenableBuilder(
          listenable: Listenable.merge([_controller, widget.coordinator]),
          builder: (_, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SpeakerDiarizationPanel(
                snapshot: _controller.speakerDiarization,
                loading: _controller.loadingSpeakerDiarization,
                busy: _controller.speakerDiarizationBusy,
                canAnalyze:
                    _controller.canPlay &&
                    !widget.coordinator.hasActiveCapture &&
                    !widget.coordinator.isBusy &&
                    !widget.coordinator.isModelOperationActive &&
                    !widget.gateway.isTranscriptionFinishing(
                      _session.sessionId,
                    ),
                onAnalyze: _startSpeakerAnalysis,
                onCancel: _controller.cancelSpeakerAnalysis,
                onInstall: widget.onOpenModels == null
                    ? null
                    : _openModelsAndRefresh,
                onRebuild: _rebuildSpeakerAnalysis,
                onDelete: _confirmDeleteSpeakerResult,
                onEdit: _editSpeaker,
                onUndo: _undoSpeakerEdit,
                editError: _controller.speakerEditError,
              ),
              if (_controller.speakerAnalysisWasCancelled)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      l10n.speakerReviewCancelled,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Future<void> _startSpeakerAnalysis() =>
      _chooseSpeakerAnalysisMode(rebuild: false);

  Future<void> _rebuildSpeakerAnalysis() =>
      _chooseSpeakerAnalysisMode(rebuild: true);

  Future<void> _chooseSpeakerAnalysisMode({required bool rebuild}) async {
    final snapshot = _controller.speakerDiarization;
    final selected = await showModalBottomSheet<_SpeakerAnalysisChoice>(
      context: context,
      backgroundColor: context.productColors.surface,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _SpeakerAnalysisSheet(
        initialSpeakerCount:
            snapshot.document?.requestedSpeakerCount ??
            snapshot.requestedSpeakerCount,
        rebuilding: rebuild,
        replacesEdits:
            snapshot.document?.hasUserEdits == true ||
            snapshot.document?.canUndoEdit == true,
      ),
    );
    if (!mounted || selected == null) return;
    if (rebuild) {
      await _controller.rebuildSpeakerDiarization(
        requestedSpeakerCount: selected.requestedSpeakerCount,
      );
    } else {
      await _controller.analyzeSpeakers(
        requestedSpeakerCount: selected.requestedSpeakerCount,
      );
    }
  }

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

  Future<void> _play(TimelineItem item) async {
    if (!_followPlaybackPosition) {
      setState(() => _followPlaybackPosition = true);
    }
    await _controller.playFrom(item);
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
      builder: (_) =>
          SafeArea(top: false, child: _ExportSheet(controller: _controller)),
    );
  }

  bool get _canEditRecord =>
      _canMutateSession &&
      !_deleting &&
      !_manualRefinementBusy &&
      _transcriptionPhase == TranscriptionPhase.idle &&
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

class _VisibleTimelineAnchor {
  const _VisibleTimelineAnchor(this.playbackId, this.distanceFromViewportTop);

  final String playbackId;
  final double distanceFromViewportTop;
}

class _SpeakerDiarizationPanel extends StatelessWidget {
  const _SpeakerDiarizationPanel({
    required this.snapshot,
    required this.loading,
    required this.busy,
    required this.canAnalyze,
    required this.onAnalyze,
    required this.onCancel,
    required this.onRebuild,
    required this.onDelete,
    required this.onEdit,
    required this.onUndo,
    this.editError,
    this.onInstall,
  });

  final SpeakerDiarizationSnapshot snapshot;
  final bool loading;
  final bool busy;
  final bool canAnalyze;
  final Future<void> Function() onAnalyze;
  final VoidCallback onCancel;
  final Future<void> Function() onRebuild;
  final Future<void> Function() onDelete;
  final Future<void> Function(String speakerId) onEdit;
  final Future<void> Function() onUndo;
  final String? editError;
  final Future<void> Function()? onInstall;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final document = snapshot.document;
    final processing =
        busy || snapshot.status == SpeakerDiarizationStatus.processing;
    final modelMissing =
        snapshot.status == SpeakerDiarizationStatus.unavailable &&
        snapshot.message?.contains(l10n.notInstalled) == true;
    if (document == null &&
        !loading &&
        !processing &&
        snapshot.message == null) {
      return Card(
        key: const Key('speaker-diarization-panel'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(15),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final summary = Row(
                children: [
                  Icon(
                    Icons.record_voice_over_rounded,
                    color: context.productColors.primary,
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.speakerAnalysis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.distinguishSpeakersInTheRecording,
                          style: TextStyle(
                            color: context.productColors.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
              final action = OutlinedButton(
                key: const Key('analyze-speakers'),
                onPressed: canAnalyze ? () => unawaited(onAnalyze()) : null,
                child: Text(l10n.analyze),
              );
              if (constraints.maxWidth < 320 ||
                  MediaQuery.textScalerOf(context).scale(12) > 16) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    summary,
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerRight, child: action),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: summary),
                  const SizedBox(width: 8),
                  action,
                ],
              );
            },
          ),
        ),
      );
    }
    return Card(
      key: const Key('speaker-diarization-panel'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: context.productColors.primaryContainer,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    Icons.record_voice_over_rounded,
                    color: context.productColors.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        document == null
                            ? l10n.speakerAnalysis
                            : l10n.speakerAnalysisSpeakers(
                                (document.speakerCount).toString(),
                              ),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        document?.hasUserEdits == true
                            ? l10n.manuallyAdjustedAppliesOnlyToThisRecording
                            : document?.requestedSpeakerCount == null
                            ? l10n.localAnalysisAutomaticCountNoIdentityRecognition
                            : l10n.localAnalysisSpeakersSpecified(
                                (document!.requestedSpeakerCount).toString(),
                              ),
                        style: TextStyle(
                          color: context.productColors.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (document != null && !processing)
                  PopupMenuButton<String>(
                    key: const Key('speaker-result-actions'),
                    tooltip: l10n.speakerAnalysisActions,
                    onSelected: (value) {
                      if (value == 'rebuild') unawaited(onRebuild());
                      if (value == 'delete') unawaited(onDelete());
                      if (value == 'undo') unawaited(onUndo());
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'rebuild',
                        enabled: canAnalyze,
                        child: Text(l10n.analyzeAgain),
                      ),
                      PopupMenuItem(
                        key: const Key('undo-speaker-edit'),
                        value: 'undo',
                        enabled: document.canUndoEdit,
                        child: Text(l10n.undoLastChange),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        enabled: canAnalyze,
                        child: Text(l10n.deleteResults),
                      ),
                    ],
                  ),
              ],
            ),
            if (loading || processing) ...[
              const SizedBox(height: 13),
              const LinearProgressIndicator(),
              const SizedBox(height: 8),
              Text(
                snapshot.cancelling
                    ? l10n.speakerReviewCancelling
                    : loading
                    ? l10n.loadingLocalResults
                    : snapshot.status != SpeakerDiarizationStatus.processing
                    ? l10n.savingSpeakerResults
                    : snapshot.message != null
                    ? '${snapshot.message}\n${l10n.speakerAnalysisLifecycleHint}'
                    : snapshot.requestedSpeakerCount == null
                    ? l10n.analyzingProcessingContinuesIfYouLeaveThis
                    : l10n.analyzingWithSpeakersProcessingContinuesIfYou(
                        (snapshot.requestedSpeakerCount).toString(),
                      ),
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
              if (snapshot.status == SpeakerDiarizationStatus.processing)
                TextButton(
                  key: const Key('cancel-speaker-analysis'),
                  onPressed: snapshot.cancelling ? null : onCancel,
                  child: Text(l10n.cancel),
                ),
            ] else if (document != null) ...[
              if (editError != null) ...[
                const SizedBox(height: 10),
                Text(
                  l10n.changesWereNotSaved((editError).toString()),
                  key: const Key('speaker-edit-error'),
                  style: TextStyle(color: context.productColors.error),
                ),
              ],
              if (snapshot.message != null) ...[
                const SizedBox(height: 10),
                Text(
                  l10n.theSpeakerOperationDidNotFinishPrevious(
                    (snapshot.message).toString(),
                  ),
                  key: const Key('speaker-rebuild-error'),
                  style: TextStyle(color: context.productColors.error),
                ),
              ],
              if (document.requestedSpeakerCount != null &&
                  document.detectedSpeakerCount !=
                      document.requestedSpeakerCount) ...[
                const SizedBox(height: 10),
                Text(
                  l10n.theNumberOfDistinguishableSpeakersDiffersFrom,
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final speakerId in document.speakerIds)
                    ActionChip(
                      key: Key('edit-$speakerId'),
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.edit_outlined, size: 15),
                      label: Text(localizedSpeakerName(document, speakerId)),
                      onPressed: () => unawaited(onEdit(speakerId)),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                key: const Key('correct-speaker-count'),
                onPressed: canAnalyze ? () => unawaited(onRebuild()) : null,
                icon: const Icon(Icons.tune_rounded, size: 18),
                label: Text(l10n.wrongCountAnalyzeAgainWithTheActual),
              ),
            ] else ...[
              const SizedBox(height: 11),
              Text(
                snapshot.message ??
                    l10n.distinguishSpeakersAndSeeTheirContributionsOn,
                style: TextStyle(
                  color: snapshot.status == SpeakerDiarizationStatus.failed
                      ? context.productColors.error
                      : context.productColors.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 11),
              OutlinedButton.icon(
                key: Key(
                  modelMissing
                      ? 'install-speaker-diarization-model'
                      : 'analyze-speakers',
                ),
                onPressed: !canAnalyze
                    ? null
                    : modelMissing && onInstall != null
                    ? () => unawaited(onInstall!())
                    : () => unawaited(onAnalyze()),
                icon: Icon(
                  modelMissing
                      ? Icons.download_rounded
                      : Icons.graphic_eq_rounded,
                ),
                label: Text(modelMissing ? l10n.openModelCenter : l10n.analyze),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SpeakerAnalysisChoice {
  const _SpeakerAnalysisChoice(this.requestedSpeakerCount);

  final int? requestedSpeakerCount;
}

class _SpeakerAnalysisSheet extends StatefulWidget {
  const _SpeakerAnalysisSheet({
    required this.initialSpeakerCount,
    required this.rebuilding,
    this.replacesEdits = false,
  });

  final int? initialSpeakerCount;
  final bool rebuilding;
  final bool replacesEdits;

  @override
  State<_SpeakerAnalysisSheet> createState() => _SpeakerAnalysisSheetState();
}

class _SpeakerAnalysisSheetState extends State<_SpeakerAnalysisSheet> {
  int? _speakerCount;
  bool _choosingCount = false;

  @override
  void initState() {
    super.initState();
    _speakerCount = widget.initialSpeakerCount;
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      widget.rebuilding
                          ? l10n.analyzeSpeakersAgain
                          : l10n.speakerAnalysis,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.distinguishDifferentSpeakersInTheRecording,
                      style: TextStyle(
                        color: context.productColors.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 18),
                    _countSelector(context),
                    const SizedBox(height: 14),
                    Text(
                      widget.replacesEdits
                          ? l10n.successfulAnalysisWillReplaceCurrentNamesMerges
                          : l10n.analysisDoesNotChangeAudioOrText,
                      key: widget.replacesEdits
                          ? const Key('speaker-rebuild-replaces-edits')
                          : null,
                      style: TextStyle(
                        color: widget.replacesEdits
                            ? context.productColors.error
                            : context.productColors.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
              child: FilledButton.icon(
                key: const Key('confirm-speaker-analysis'),
                onPressed: () => Navigator.pop(
                  context,
                  _SpeakerAnalysisChoice(_speakerCount),
                ),
                icon: const Icon(Icons.graphic_eq_rounded),
                label: Text(
                  widget.rebuilding
                      ? l10n.replaceAnalysisResults
                      : l10n.analyze,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _countSelector(BuildContext context) {
    return Material(
      color: context.productColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: context.productColors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            expanded: _choosingCount,
            child: InkWell(
              key: const Key('speaker-count-selector'),
              onTap: () => setState(() => _choosingCount = !_choosingCount),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Icon(
                      Icons.people_outline_rounded,
                      color: context.productColors.primary,
                      size: 22,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.speakerCount,
                            style: TextStyle(
                              color: context.productColors.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _speakerCount == null
                                ? l10n.automatic
                                : l10n.speakers((_speakerCount).toString()),
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      _choosingCount
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      color: context.productColors.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_choosingCount)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  _countOption(null, l10n.automaticChooseWhenUnsure),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final columns =
                          (constraints.maxWidth /
                                  (64 *
                                      MediaQuery.textScalerOf(
                                        context,
                                      ).scale(1)))
                              .floor()
                              .clamp(2, 4);
                      final width =
                          (constraints.maxWidth - (columns - 1) * 8) / columns;
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (
                            var count = 1;
                            count <= maximumRequestedSpeakerCount;
                            count++
                          )
                            SizedBox(
                              width: width,
                              child: _countOption(
                                count,
                                l10n.speakers((count).toString()),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _countOption(int? count, String label) {
    final selected = _speakerCount == count;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected
            ? context.productColors.primaryContainer
            : context.productColors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected
                ? context.productColors.primary
                : context.productColors.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key(
            count == null ? 'speaker-count-auto' : 'speaker-count-$count',
          ),
          onTap: () => setState(() {
            _speakerCount = count;
            _choosingCount = false;
          }),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: selected
                      ? context.productColors.primary
                      : context.productColors.onSurface,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 14,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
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
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: hasGaps
            ? context.productColors.tertiaryContainer
            : context.productColors.primaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            hasGaps
                ? Icons.warning_amber_rounded
                : Icons.verified_user_outlined,
            color: hasGaps
                ? context.productColors.tertiary
                : context.productColors.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              outcome.committedMs == 0 && outcome.corruptChunks > 0
                  ? l10n.recoveryNoPlayableAudio
                  : l10n.preserved(
                      (hasGaps
                              ? (outcome.rpoIsUpperBound
                                    ? l10n.recoveryCompleteRecordingEndedUnexpectedly
                                    : l10n.recoveryCompleteGapsConfirmed)
                              : l10n.recoveryCompleteOriginalContentIsContinuous)
                          .toString(),
                      (formatDuration(outcome.committedMs)).toString(),
                      (!outcome.rpoKnown
                              ? l10n.theLengthOfTheUnsavedEndingIs
                              : outcome.rpoIsUpperBound
                              ? l10n.theUnsavedEndingIsAtMostAbout(
                                  (outcome.rpoMs).toString(),
                                )
                              : l10n.finalGapMs((outcome.rpoMs).toString()))
                          .toString(),
                      (transcriptionFailed
                              ? l10n.localTranscriptionIsNotComplete
                              : '')
                          .toString(),
                    ),
              style: TextStyle(
                color: hasGaps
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
    final hasGaps =
        session.hasConfirmedGaps ||
        session.status == SessionStatus.completedWithGaps;
    return Wrap(
      spacing: ProductMetrics.inlineGap,
      runSpacing: ProductMetrics.compactGap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _HeaderMeta(label: sessionDateLabel(session)),
        _HeaderMeta(label: formatDuration(session.durationMs), tabular: true),
        if (hasGaps)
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
      padding: const EdgeInsets.all(14),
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
  const _TranscriptionBanner({required this.phase, required this.failed});

  final TranscriptionPhase phase;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final showFailure = phase == TranscriptionPhase.idle && failed;
    final message = showFailure
        ? strings.transcriptProcessingFailed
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
    ];
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const Key('transcript-processing-banner'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: showFailure
              ? context.productColors.tertiaryContainer
              : context.productColors.primaryContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 18,
              child: showFailure
                  ? Icon(Icons.info_outline_rounded, size: 18, color: color)
                  : const CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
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

class _Skip15Icon extends StatelessWidget {
  const _Skip15Icon({required this.forward});

  final bool forward;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: 28,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Transform.flip(
              flipX: forward,
              child: const Icon(Icons.replay_rounded, size: 28),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '15',
                textScaler: TextScaler.noScaling,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontSize: 9,
                  fontWeight: FontWeight.w600,
                  color: IconTheme.of(context).color,
                  height: 1,
                  letterSpacing: 0,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlaybackBar extends StatefulWidget {
  const _PlaybackBar({
    required this.controller,
    required this.showAi,
    required this.onAi,
  });

  final SessionDetailController controller;
  final bool showAi;
  final VoidCallback? onAi;

  @override
  State<_PlaybackBar> createState() => _PlaybackBarState();
}

class _PlaybackBarState extends State<_PlaybackBar> {
  double? _dragPositionMs;

  String _speedLabel(double speed) =>
      '${speed == speed.truncateToDouble() ? speed.toInt() : speed}×';

  Future<void> _openPlaybackSpeed() async {
    final controller = widget.controller;
    final speed = await showPreferencePicker<double>(
      context,
      title: context.strings.playbackSpeed,
      keyPrefix: 'playback-speed',
      options: SessionDetailController.playbackSpeeds,
      selected: controller.playbackSpeed,
      label: _speedLabel,
    );
    if (mounted && speed != null) await controller.setPlaybackSpeed(speed);
  }

  Future<void> _openPlaybackSound() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => PlaybackSoundSheet(controller: widget.controller),
  );

  double _labelWidth(String text, TextStyle? style) => TextPainter.computeWidth(
    text: TextSpan(text: text, style: style),
    textScaler: MediaQuery.textScalerOf(context),
    textDirection: Directionality.of(context),
    locale: Localizations.maybeLocaleOf(context),
  ).ceilToDouble();

  Widget _progress(
    int durationMs,
    bool enabled,
    double width,
    Widget back,
    Widget forward,
  ) {
    final controller = widget.controller;
    final maximum = durationMs <= 0 ? 1.0 : durationMs.toDouble();
    final value = (_dragPositionMs ?? controller.playbackPositionMs.toDouble())
        .clamp(0.0, maximum);
    String time(int ms) {
      final full = formatDuration(ms);
      return durationMs >= Duration.millisecondsPerHour
          ? full
          : full.substring(3);
    }

    final timeStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: context.productColors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    const target = ProductMetrics.touchTarget;
    const trackInset =
        target + ProductMetrics.compactGap + ProductMetrics.inlineGap;
    // On large type, let long timestamps use the space below the skip buttons.
    final total = time(durationMs);
    final timeWidth =
        2 * _labelWidth(total, timeStyle) + ProductMetrics.inlineGap;
    final inset = ((width - timeWidth) / 2).clamp(0.0, trackInset);
    return Stack(
      children: [
        Row(
          children: [
            back,
            const SizedBox(width: ProductMetrics.compactGap),
            Expanded(
              child: SizedBox(
                height: target,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 2,
                    activeTrackColor: context.productColors.primary,
                    inactiveTrackColor:
                        context.productColors.surfaceContainerHighest,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 5,
                    ),
                    // Inset the painted track while keeping both ends draggable.
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: ProductMetrics.inlineGap,
                    ),
                  ),
                  child: Slider(
                    key: const Key('product-playback-slider'),
                    value: value,
                    max: maximum,
                    semanticFormatterCallback: (v) =>
                        l10n.playbackPositionOfDuration(
                          formatDuration(v.round()),
                          formatDuration(durationMs),
                        ),
                    onChanged: enabled
                        ? (v) => setState(() => _dragPositionMs = v)
                        : null,
                    onChangeEnd: enabled
                        ? (v) {
                            setState(() => _dragPositionMs = null);
                            unawaited(controller.seekToMs(v.round()));
                          }
                        : null,
                  ),
                ),
              ),
            ),
            const SizedBox(width: ProductMetrics.compactGap),
            forward,
          ],
        ),
        Padding(
          padding: EdgeInsets.only(
            top: inset < target
                ? target
                : target / 2 + ProductMetrics.inlineGap,
            left: inset,
            right: inset,
          ),
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Text(
                      time(value.round()),
                      key: const Key('product-playback-position'),
                      style: timeStyle,
                    ),
                    Text(
                      total,
                      key: const Key('product-playback-status'),
                      style: timeStyle,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final controller = widget.controller;
    final playback = controller.playback;
    final durationMs = controller.playbackDurationMs;
    final positionMs = controller.playbackPositionMs;
    final hasAudio = controller.canPlay && durationMs > 0;
    final ready = hasAudio && !controller.playbackBusy;
    const target = ProductMetrics.touchTarget;
    final iconStyle = IconButton.styleFrom(
      fixedSize: Size.square(target),
      minimumSize: Size.square(target),
      foregroundColor: context.productColors.onSurface,
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final play = IconButton.filled(
      key: const Key('product-playback-toggle'),
      style: iconStyle.copyWith(
        fixedSize: const WidgetStatePropertyAll(
          Size.square(ProductMetrics.rowHeight),
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? null
              : context.productColors.onSurface,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? null
              : context.productColors.surface,
        ),
      ),
      tooltip: playback.isPlaying
          ? strings.pausePlayback
          : positionMs <= 0 || positionMs >= durationMs || playback.isCompleted
          ? strings.playRecordingFromStart
          : strings.resumePlayback,
      onPressed: ready ? controller.togglePlayback : null,
      icon: Icon(
        playback.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
        size: 32,
      ),
    );
    Widget skip(bool forward) => IconButton(
      key: Key(
        forward ? 'product-playback-forward15' : 'product-playback-back15',
      ),
      style: iconStyle,
      tooltip: forward ? strings.skipForward15 : strings.skipBack15,
      onPressed: ready && (forward ? positionMs < durationMs : positionMs > 0)
          ? () => controller.seekToMs(
              controller.playbackPositionMs + (forward ? 15000 : -15000),
            )
          : null,
      icon: _Skip15Icon(forward: forward),
    );
    final speedLabel = _speedLabel(controller.playbackSpeed);
    final speedStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final askStyle = Theme.of(context).textTheme.titleSmall;
    // Reserve enough space for fractional rates next to the rounded end.
    const sideMinimum = 2 * target + ProductMetrics.itemGap;
    final speedWidth = math.max(
      sideMinimum - target - ProductMetrics.inlineGap,
      _labelWidth(speedLabel, speedStyle) + ProductMetrics.inlineGap,
    );
    final settingsWidth = target + ProductMetrics.inlineGap + speedWidth;
    final options = Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          top: ProductMetrics.compactGap,
          bottom: ProductMetrics.compactGap,
          child: Ink(
            decoration: ShapeDecoration(
              color: context.productColors.surfaceContainerLow,
              shape: const StadiumBorder(),
            ),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: const Key('product-playback-sound'),
              style: iconStyle,
              tooltip: strings.playbackVolume,
              onPressed: _openPlaybackSound,
              icon: Icon(
                controller.playbackSound.volume == 0
                    ? Icons.volume_off_outlined
                    : Icons.volume_up_outlined,
                size: ProductMetrics.iconMedium,
              ),
            ),
            SizedBox(
              width: ProductMetrics.inlineGap,
              height: ProductMetrics.iconSmall,
              child: VerticalDivider(
                thickness: 1,
                color: context.productColors.outlineVariant,
              ),
            ),
            Expanded(
              child: TextButton(
                key: const Key('product-playback-speed'),
                style: TextButton.styleFrom(
                  foregroundColor: context.productColors.onSurface,
                  textStyle: speedStyle,
                  minimumSize: const Size(target, target),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: controller.playbackBusy ? null : _openPlaybackSpeed,
                child: Semantics(
                  label: '${strings.playbackSpeed}, $speedLabel',
                  excludeSemantics: true,
                  child: Text(speedLabel),
                ),
              ),
            ),
          ],
        ),
      ],
    );
    final askWidth = math.max(
      sideMinimum,
      ProductMetrics.icon +
          ProductMetrics.inlineGap +
          2 * ProductMetrics.itemGap +
          _labelWidth(strings.homeAskAi, askStyle),
    );
    Widget ask({required bool showLabel, double minWidth = sideMinimum}) =>
        widget.showAi
        ? TextButton(
            key: const Key('product-session-ai'),
            onPressed: widget.onAi,
            style: TextButton.styleFrom(
              backgroundColor: context.productColors.primaryContainer,
              foregroundColor: context.productColors.onPrimaryContainer,
              textStyle: askStyle,
              shape: const StadiumBorder(),
              minimumSize: Size(
                showLabel ? minWidth : target,
                target - 2 * ProductMetrics.compactGap,
              ),
              visualDensity: VisualDensity.standard,
              padding: EdgeInsets.symmetric(
                horizontal: showLabel ? ProductMetrics.itemGap : 0,
              ),
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            child: showLabel
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.auto_awesome_outlined,
                        size: ProductMetrics.icon,
                      ),
                      const SizedBox(width: ProductMetrics.inlineGap),
                      Text(strings.homeAskAi),
                    ],
                  )
                : Tooltip(
                    message: strings.homeAskAi,
                    child: const Icon(Icons.auto_awesome_outlined),
                  ),
          )
        : const SizedBox.shrink();
    return Material(
      color: context.productColors.surface,
      shape: Border(
        top: BorderSide(color: context.productColors.outlineVariant),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: ProductMetrics.inlineGap),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            ProductMetrics.gutter,
            ProductMetrics.itemGap,
            ProductMetrics.gutter,
            0,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (controller.playbackError != null)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        strings.playbackFailedOriginalContentIsUnchanged,
                        style: TextStyle(color: context.productColors.error),
                      ),
                    ),
                    IconButton(
                      onPressed: controller.clearPlaybackError,
                      tooltip: strings.dismissPlaybackError,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              if (!hasAudio)
                Row(
                  children: [
                    Expanded(child: Text(strings.playbackUnavailable)),
                    ask(showLabel: true),
                  ],
                )
              else
                LayoutBuilder(
                  builder: (context, constraints) {
                    final sideWidth =
                        (constraints.maxWidth - ProductMetrics.rowHeight) / 2;
                    final separateOptions = sideWidth < settingsWidth;
                    final showLabel =
                        widget.showAi &&
                        askWidth <=
                            (separateOptions
                                ? constraints.maxWidth -
                                      settingsWidth -
                                      ProductMetrics.inlineGap
                                : sideWidth);
                    final groupWidth = showLabel && !separateOptions
                        ? math.max(settingsWidth, askWidth)
                        : settingsWidth;
                    final controls = SizedBox(
                      width: groupWidth,
                      child: options,
                    );
                    final askButton = ask(
                      showLabel: showLabel,
                      minWidth: separateOptions ? sideMinimum : groupWidth,
                    );
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _progress(
                          durationMs,
                          ready,
                          constraints.maxWidth,
                          skip(false),
                          skip(true),
                        ),
                        const SizedBox(height: ProductMetrics.itemGap),
                        if (separateOptions) ...[
                          Center(child: play),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [controls, askButton],
                          ),
                        ] else
                          Row(
                            children: [
                              Expanded(
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: controls,
                                ),
                              ),
                              play,
                              Expanded(
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: askButton,
                                ),
                              ),
                            ],
                          ),
                      ],
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExportSheet extends StatelessWidget {
  const _ExportSheet({required this.controller});

  final SessionDetailController controller;

  Future<void> _confirmShare(
    BuildContext context,
    SessionShareFormat format,
    String label,
  ) async {
    final session = controller.session;
    final scope = switch (format) {
      SessionShareFormat.text ||
      SessionShareFormat.markdown => l10n.shareRecordTextScope,
      SessionShareFormat.audio => l10n.shareRecordAudioScope,
      SessionShareFormat.original => l10n.shareRecordOriginalScope,
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(l10n.shareRecordConfirm),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                final title = controller.session.title;
                return Text(title.isEmpty ? l10n.untitledRecording : title);
              },
            ),
            Text(
              format == SessionShareFormat.original
                  ? session.originalAudioName
                  : label,
            ),
            const SizedBox(height: 12),
            Text(scope),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('confirm-share-record'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.shareRecordConfirm),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await controller.shareStandalone(format);
    }
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final result = controller.exportResult;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.shareAndExport,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: ProductMetrics.inlineGap),
              Text(
                l10n.textSharingUsesValidRefinedTextWhen,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: context.productColors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: ProductMetrics.gutter),
              LayoutBuilder(
                builder: (context, constraints) {
                  final formats = {
                    SessionShareFormat.text: l10n.plainTextTxt,
                    SessionShareFormat.markdown: 'Markdown',
                    SessionShareFormat.audio: l10n.continuousWav,
                    if (controller.session.originalAudioName.isNotEmpty)
                      SessionShareFormat.original: l10n.shareImportedOriginal,
                  };
                  const gap = ProductMetrics.inlineGap;
                  final width = constraints.maxWidth;
                  final half = (width - gap) / 2;
                  final singleColumn =
                      half < MediaQuery.textScalerOf(context).scale(130);
                  final busy = controller.sharing || controller.exporting;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final entry in formats.entries)
                        SizedBox(
                          width: singleColumn ? width : half,
                          child: OutlinedButton(
                            key: Key('share-session-${entry.key.name}'),
                            onPressed: busy
                                ? null
                                : () => _confirmShare(
                                    context,
                                    entry.key,
                                    entry.value,
                                  ),
                            child: Text(
                              entry.value,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      SizedBox(
                        width: singleColumn || formats.length.isEven
                            ? width
                            : half,
                        child: OutlinedButton.icon(
                          key: const Key('copy-session-text'),
                          onPressed: busy ? null : controller.copyFullText,
                          icon: const Icon(
                            Icons.copy_rounded,
                            size: ProductMetrics.icon,
                          ),
                          label: Text(l10n.copyFullText),
                        ),
                      ),
                    ],
                  );
                },
              ),
              if (controller.exportNotice != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    controller.exportNotice!,
                    key: const Key('session-copy-notice'),
                    semanticsLabel: controller.exportNotice,
                  ),
                ),
              if (controller.session.hasConfirmedGaps)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: RecordGapNotice(
                    l10n.thisRecordingHasGapsTextExportsInclude,
                  ),
                ),
              if (controller.sharing) const LinearProgressIndicator(),
              const Divider(height: 32),
              Text(
                l10n.completeRecording,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                controller.session.isAudioImport
                    ? l10n.audioImportArchiveContents
                    : l10n.momentaiIncludesRefinedAndOriginalTranscriptsSpeaker,
                style: TextStyle(
                  color: context.productColors.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 20),
              if (controller.exporting)
                Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Column(
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text(l10n.creatingAndVerifyingExport),
                      ],
                    ),
                  ),
                )
              else if (result != null) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        _ExportRow(
                          label: l10n.exportSize,
                          value: formatBytes(result.archiveByteCount),
                        ),
                        const Divider(height: 22),
                        _ExportRow(
                          label: l10n.timeline,
                          value: l10n.items(
                            (result.timelineItemCount).toString(),
                          ),
                        ),
                        const Divider(height: 22),
                        _ExportRow(
                          label: l10n.transcript,
                          value: l10n.entries(
                            (result.transcriptCount).toString(),
                          ),
                        ),
                        const Divider(height: 22),
                        _ExportRow(
                          label: l10n.text,
                          value: _exportTextLabel(result),
                        ),
                        const Divider(height: 22),
                        _ExportRow(
                          label: l10n.images,
                          value: l10n.photos((result.imageCount).toString()),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'SHA-256 ${_shortHash(result.archiveSha256)}',
                  style: TextStyle(
                    color: context.productColors.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('share-product-export'),
                    onPressed: controller.sharing
                        ? null
                        : controller.shareExport,
                    icon: controller.sharing
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.ios_share_rounded),
                    label: Text(
                      controller.sharing
                          ? l10n.openingShareSheet
                          : l10n.shareMomentAI,
                    ),
                  ),
                ),
              ] else
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('generate-product-export'),
                    onPressed: controller.sharing
                        ? null
                        : controller.generateExport,
                    icon: const Icon(Icons.archive_outlined),
                    label: Text(l10n.createExport),
                  ),
                ),
              if (controller.exportError != null) ...[
                const SizedBox(height: 12),
                Text(
                  sessionTransferError(controller.exportError!),
                  style: TextStyle(color: context.productColors.error),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  static String _shortHash(String value) => value.length <= 16
      ? value
      : '${value.substring(0, 8)}…${value.substring(value.length - 8)}';

  static String _exportTextLabel(SessionExportResult result) {
    if (result.canonicalTextLayer == 'refined') {
      final fallback = result.fallbackTranscriptCount;
      return fallback == 0
          ? l10n.refinedSegments((result.refinedTranscriptCount).toString())
          : l10n.refinedOriginal(
              (result.refinedTranscriptCount).toString(),
              (fallback).toString(),
            );
    }
    return l10n.originalTranscript;
  }
}

class _ExportRow extends StatelessWidget {
  const _ExportRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    return Row(
      children: [
        Expanded(child: Text(label)),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
      ],
    );
  }
}
