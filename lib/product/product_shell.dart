import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../core/ai/ai_models.dart' show AiCitation;
import '../core/ai/ai_session_engine.dart';
import '../core/asr/bailian_recording.dart';
import '../core/asr/post_transcription.dart';
import '../core/capture/capture_gateway.dart';
import '../core/models/local_model_manager.dart';
import '../core/session/session_experience_gateway.dart';
import '../core/session/session_repository.dart';
import '../core/session/session_transfer_gateway.dart';
import '../core/system/product_system_gateway.dart';
import '../core/updates/app_release.dart';
import '../core/updates/update_controller.dart';
import '../domain/session/recovery.dart';
import '../domain/session/session_summary.dart';
import 'ai_services.dart';
import 'app_coordinator.dart';
import 'appearance_preference.dart';
import 'canonical_session_text.dart';
import 'home_preferences.dart';
import 'local_search.dart';
import 'pages/ai_hub_page.dart';
import 'pages/audio_import_page.dart';
import 'pages/capture_page.dart';
import 'pages/home_page.dart';
import 'pages/local_models_page.dart';
import 'pages/privacy_permissions_page.dart';
import 'pages/recovery_page.dart';
import 'pages/session_detail_page.dart';
import 'pages/session_import_page.dart';
import 'pages/settings_page.dart';
import 'pages/storage_management_page.dart';
import 'pages/update_page.dart';
import 'post_recording_ai_preference.dart';
import 'session_ai_source.dart';

enum _ImportType { audio, archive }

class MomentAIProductShell extends StatefulWidget {
  const MomentAIProductShell({
    super.key,
    required this.captureGateway,
    required this.sessionRepository,
    required this.sessionExperienceGateway,
    required this.systemGateway,
    this.diagnosticsBuilder,
    this.transferGateway = const NativeSessionTransferGateway(),
    this.aiServices,
    this.localModelManager,
    this.backgroundModelWorkActivity,
    this.postPreference,
    this.appearancePreference,
    this.postRecordingAiPreference,
    this.bailian,
  });

  final CaptureGateway captureGateway;
  final SessionRepository sessionRepository;
  final SessionExperienceGateway sessionExperienceGateway;
  final ProductSystemGateway systemGateway;
  final WidgetBuilder? diagnosticsBuilder;
  final SessionTransferGateway transferGateway;
  final AiServices? aiServices;
  final LocalModelManager? localModelManager;
  final ValueListenable<bool>? backgroundModelWorkActivity;
  final PostLanguagePreference? postPreference;
  final AppearancePreference? appearancePreference;
  final PostRecordingAiPreference? postRecordingAiPreference;
  final BailianRecording? bailian;

  @override
  State<MomentAIProductShell> createState() => _MomentAIProductShellState();
}

class _MomentAIProductShellState extends State<MomentAIProductShell>
    with WidgetsBindingObserver {
  late final UpdateController _updates;
  var _sharing = false;
  late final AppCoordinator _coordinator;
  late final AiServices _aiServices;
  late final AiSessionEngine _chatEngine;
  final _hubKey = GlobalKey<AiHubPageState>();
  final _homePreferences = HomePreferences();
  late final _postAi =
      widget.postRecordingAiPreference ?? PostRecordingAiPreference();
  bool _selecting = false;
  bool _aiTabVisited = false;
  late final _postPreference =
      widget.postPreference ?? PostLanguagePreference();
  var _selectedIndex = 0;
  var _importOpen = false;

  @override
  void initState() {
    super.initState();
    _aiServices =
        widget.aiServices ??
        AiServices.platform(speechSettings: widget.bailian?.settings);
    _chatEngine = _aiServices.createChatEngine();
    unawaited(_homePreferences.initialize());
    unawaited(_postAi.initialize());
    _coordinator = AppCoordinator(
      bailian: widget.bailian,
      captureGateway: widget.captureGateway,
      sessionRepository: widget.sessionRepository,
      systemGateway: widget.systemGateway,
      modelOperationActive: () =>
          (widget.localModelManager?.hasOperation ?? false) ||
          (widget.backgroundModelWorkActivity?.value ?? false),
      modelOperationChanges: Listenable.merge([
        widget.localModelManager,
        widget.backgroundModelWorkActivity,
      ]),
    );
    widget.sessionExperienceGateway.gapRepairs?.addListener(_refreshGapStatus);
    unawaited(_postPreference.initialize());
    _updates = UpdateController(
      platform: Platform.isIOS ? UpdatePlatform.ios : UpdatePlatform.android,
      system: () => _coordinator.system,
      busy: () => _updateBlocked,
    );
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initializeProduct());
    unawaited(widget.localModelManager?.initialize());
  }

  bool get _updateBlocked =>
      !mounted ||
      _importOpen ||
      _sharing ||
      _coordinator.isLoading ||
      _coordinator.isBusy ||
      _coordinator.hasActiveCapture ||
      _coordinator.isCaptureActionBusy ||
      _coordinator.isModelOperationActive ||
      _coordinator.sessions.any(
        (item) => widget.sessionExperienceGateway
            .transcriptionPhase(item.sessionId)
            .isProcessing,
      );

  Future<void> _initializeProduct() async {
    await _coordinator.initialize();
    if (mounted) await _checkAutomatically();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_updates.refreshInstallPermission());
      unawaited(_checkAutomatically());
    }
  }

  bool get _canRemind =>
      !_updateBlocked &&
      !_selecting &&
      _selectedIndex == 0 &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      ModalRoute.of(context)?.isCurrent == true &&
      MediaQuery.viewInsetsOf(context).bottom == 0;

  Future<void> _checkAutomatically() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    if (_coordinator.system.appVersion.isEmpty) return;
    await _updates.initialize();
    if (_updateBlocked) return;
    await _updates.check();
    if (!mounted || !_updates.needsReminder || !_canRemind) return;
    await _updates.dismiss();
    if (mounted && _canRemind && _updates.automatic && _updates.available) {
      await showUpdateSheet(context, _updates);
    }
  }

  void _refreshGapStatus() {
    if (mounted) unawaited(_coordinator.refreshSessions());
  }

  @override
  void dispose() {
    widget.sessionExperienceGateway.gapRepairs?.removeListener(
      _refreshGapStatus,
    );
    WidgetsBinding.instance.removeObserver(this);
    _updates.dispose();
    _chatEngine.dispose();
    _homePreferences.dispose();
    _coordinator.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final pages = [
      ProductHomePage(
        aiServices: _aiServices,
        modelManager: widget.localModelManager,
        coordinator: _coordinator,
        gateway: widget.sessionExperienceGateway,
        preferences: _homePreferences,
        active: _selectedIndex == 0,
        onAskAi: _openSelectedChat,
        onShareSelection: _shareSelection,
        onOpenSearchHit: (session, target) =>
            _openSession(session, searchTarget: target),
        onSelectionModeChanged: (value) => setState(() => _selecting = value),
        onOpenCapture: _openCapture,
        onImport: _openImport,
        onOpenStorage: _openStorage,
        onOpenSession: _openSession,
        onOpenRecovery: _openRecovery,
        onOpenPrivacy: _openPrivacy,
        onOpenModels: _openLocalModels,
      ),
      _aiTabVisited
          ? _hub(active: _selectedIndex == 1)
          : const SizedBox.shrink(),
      ProductSettingsPage(
        updates: _updates,
        appearancePreference: widget.appearancePreference,
        postRecordingAiPreference: _postAi,
        active: _selectedIndex == 2,
        homePreferences: _homePreferences,
        postPreference: _postPreference,
        coordinator: _coordinator,
        aiServices: _aiServices,
        localModelManager: widget.localModelManager,
        onOpenStorage: _openStorage,
        onOpenPrivacy: _openPrivacy,
        openDiagnostics: widget.diagnosticsBuilder == null
            ? null
            : _openDiagnostics,
      ),
    ];
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: IndexedStack(
          index: _selectedIndex,
          children: [
            for (var i = 0; i < pages.length; i++)
              TickerMode(
                enabled: i == _selectedIndex,
                child: ExcludeFocus(
                  excluding: i != _selectedIndex,
                  child: pages[i],
                ),
              ),
          ],
        ),
      ),
      bottomNavigationBar:
          (_selectedIndex == 0 && _selecting) ||
              (_selectedIndex == 1 &&
                  MediaQuery.viewInsetsOf(context).bottom > 0)
          ? null
          : NavigationBar(
              selectedIndex: _selectedIndex,
              onDestinationSelected: _selectTab,
              destinations: [
                NavigationDestination(
                  icon: Icon(Icons.home_outlined),
                  selectedIcon: Icon(Icons.home_rounded),
                  label: l10n.home,
                ),
                NavigationDestination(
                  key: const Key('tab-ai'),
                  icon: Icon(Icons.auto_awesome_outlined),
                  selectedIcon: Icon(Icons.auto_awesome),
                  label: 'AI',
                ),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings_rounded),
                  label: l10n.settings,
                ),
              ],
            ),
    );
  }

  void _selectTab(int index) {
    if (index == _selectedIndex) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedIndex = index;
      if (index == 1) _aiTabVisited = true;
    });
    if (index == 0 || index == 1) unawaited(_coordinator.refreshSessions());
  }

  Widget _hub({required bool active, SessionSummary? origin}) =>
      AnimatedBuilder(
        animation: _coordinator,
        builder: (context, _) => AiHubPage(
          key: origin == null ? _hubKey : null,
          services: _aiServices,
          engine: _chatEngine,
          active: active,
          recordings: _coordinator.sessions,
          initialRecords: origin == null ? null : [origin],
          loadSource: (id) => loadSessionAiSource(
            sessionId: id,
            coordinator: _coordinator,
            gateway: widget.sessionExperienceGateway,
          ),
          onOpenRecord: (record, {citation}) async {
            late final SessionSummary source;
            try {
              source = await widget.sessionRepository.getSession(
                record.sessionId,
              );
            } catch (_) {
              if (!mounted || !context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(l10n.citationRecordingMissing)),
              );
              await _coordinator.refreshSessions();
              return;
            }
            if (context.mounted &&
                (origin != null || _selectedIndex == 1) &&
                ModalRoute.isCurrentOf(context) == true) {
              await _openSession(source, citation: citation);
            }
          },
          onReturnToRecord: origin == null
              ? null
              : () => Navigator.of(context).pop(),
          onShareText: widget.transferGateway.sharePlainText,
        ),
      );

  bool _openSelectedChat(List<SessionSummary> records) {
    if (records.isEmpty) return false;
    if (_chatEngine.busy ||
        (_hubKey.currentState?.changingOrSending ?? false)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.aiIsProcessingOrDataIsNot)));
      return false;
    }
    _selectTab(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_hubKey.currentState?.startWithRecords(records));
    });
    return true;
  }

  Future<void> _askFromDetail(SessionSummary session) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            body: SafeArea(child: _hub(active: true, origin: session)),
          ),
        ),
      );

  Future<void> _shareSelection(List<SessionSummary> selection) async {
    if (selection.isEmpty || _sharing) return;
    _sharing = true;
    try {
      await _shareText(selection);
    } finally {
      _sharing = false;
    }
  }

  Future<void> _shareText(List<SessionSummary> selection) async {
    final parts = <String>[];
    for (final selected in selection) {
      final session = await widget.sessionRepository.getSession(
        selected.sessionId,
      );
      final gateway = widget.sessionExperienceGateway;
      final text = canonicalSessionText(
        timeline: await gateway.timeline(session.directory),
        refinement: await gateway.fullTextRefinement(session.directory),
      ).fullText;
      final title = session.title.trim().isEmpty
          ? l10n.untitledRecording
          : session.title;
      parts.add(text.isEmpty ? title : '$title\n$text');
    }
    if (mounted) {
      await widget.transferGateway.sharePlainText(
        parts.join('\n\n'),
        sessionIds: [for (final s in selection) s.sessionId],
      );
    }
  }

  void _openCapture() {
    Navigator.of(context)
        .push<void>(
          MaterialPageRoute(
            builder: (_) => ProductCapturePage(
              coordinator: _coordinator,
              onOpenDetails: _replaceCaptureWithDetails,
            ),
          ),
        )
        .then((_) => _coordinator.refreshSessions());
  }

  Future<void> _openLocalModels() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => LocalTranscriptionModelsPage(
        coordinator: _coordinator,
        manager: widget.localModelManager,
      ),
    ),
  );

  Future<void> _openStorage() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => StorageManagementPage(
        coordinator: _coordinator,
        gateway: widget.sessionExperienceGateway,
      ),
    ),
  );

  Future<void> _openPrivacy() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => PrivacyPermissionsPage(coordinator: _coordinator),
    ),
  );

  Future<void> _openSession(
    SessionSummary session, {
    SearchNavigationTarget? searchTarget,
    AiCitation? citation,
  }) {
    return Navigator.of(context)
        .push<void>(
          MaterialPageRoute(
            builder: (_) => ProductSessionDetailPage(
              postPreference: _postPreference,
              modelManager: widget.localModelManager,
              session: session,
              gateway: widget.sessionExperienceGateway,
              coordinator: _coordinator,
              initialSearchTarget: searchTarget,
              initialCitation: citation,
              onAskAi: _askFromDetail,
              aiServices: _aiServices,
              transferGateway: widget.transferGateway,
              onOpenModels: _openLocalModels,
            ),
          ),
        )
        .then((_) => _coordinator.refreshSessions());
  }

  void _openRecovery(RecoveryCandidate candidate) {
    Navigator.of(context)
        .push<void>(
          MaterialPageRoute(
            builder: (_) => ProductRecoveryPage(
              postPreference: _postPreference,
              modelManager: widget.localModelManager,
              onOpenModels: _openLocalModels,
              candidate: candidate,
              onAskAi: _askFromDetail,
              coordinator: _coordinator,
              gateway: widget.sessionExperienceGateway,
              aiServices: _aiServices,
            ),
          ),
        )
        .then((_) => _coordinator.refreshSessions());
  }

  Future<void> _openImport() async {
    if (_importOpen || _coordinator.hasActiveCapture || _coordinator.isBusy) {
      return;
    }
    _importOpen = true;
    try {
      final type = await showModalBottomSheet<_ImportType>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                key: const Key('choose-audio-import'),
                leading: const Icon(Icons.audio_file_outlined),
                title: Text(l10n.importAudioFile),
                subtitle: const Text('M4A · MP3 · WAV'),
                onTap: () => Navigator.pop(context, _ImportType.audio),
              ),
              ListTile(
                key: const Key('choose-session-import'),
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text(l10n.chooseMomentAIFile),
                onTap: () => Navigator.pop(context, _ImportType.archive),
              ),
            ],
          ),
        ),
      );
      if (type == null || !mounted) return;
      final session = await Navigator.of(context).push<SessionSummary>(
        MaterialPageRoute(
          builder: (_) => type == _ImportType.audio
              ? const AudioImportPage()
              : SessionImportPage(gateway: widget.transferGateway),
        ),
      );
      if (!mounted) return;
      await _coordinator.refreshSessions();
      if (mounted && session != null) await _openSession(session);
    } finally {
      _importOpen = false;
    }
  }

  Future<void> _replaceCaptureWithDetails(String sessionId) async {
    final session = await widget.sessionRepository.getSession(sessionId);
    if (!mounted) return;
    await Navigator.of(context).pushReplacement<void, void>(
      MaterialPageRoute(
        builder: (_) => ProductSessionDetailPage(
          postPreference: _postPreference,
          modelManager: widget.localModelManager,
          session: session,
          gateway: widget.sessionExperienceGateway,
          coordinator: _coordinator,
          transcriptionMayBeFinishing: !_coordinator.capture.recordingOnly,
          onAskAi: _askFromDetail,
          showSavedConfirmation: true,
          postRecordingAi: _postAi,
          aiServices: _aiServices,
          transferGateway: widget.transferGateway,
          onOpenModels: _openLocalModels,
        ),
      ),
    );
    if (mounted) await _coordinator.refreshSessions();
  }

  void _openDiagnostics() {
    final builder = widget.diagnosticsBuilder;
    if (builder == null) return;
    Navigator.of(context).push<void>(MaterialPageRoute(builder: builder));
  }
}
