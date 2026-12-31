import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/session/session_experience_gateway.dart';
import '../../domain/session/session_summary.dart';
import '../../l10n/app_localization.dart';
import '../app_coordinator.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../widgets/settings_navigation_row.dart';

class StorageManagementPage extends StatefulWidget {
  const StorageManagementPage({
    super.key,
    required this.coordinator,
    required this.gateway,
  });

  final AppCoordinator coordinator;
  final SessionExperienceGateway gateway;

  @override
  State<StorageManagementPage> createState() => _StorageManagementPageState();
}

class _StorageManagementPageState extends State<StorageManagementPage> {
  final _selected = <String>{};
  var _selecting = false;
  var _deleting = false;
  var _refreshing = false;
  (int, int)? _partial;

  AppCoordinator get _coordinator => widget.coordinator;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    if (_refreshing || _deleting) return;
    setState(() => _refreshing = true);
    try {
      await _coordinator.refreshSessions();
      if (mounted && _coordinator.sessionsError == null) {
        _selected.retainAll(_coordinator.sessions.map((s) => s.sessionId));
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _toggleSelection() => setState(() {
    _selecting = !_selecting;
    _selected.clear();
    _partial = null;
  });

  Future<void> _delete(List<SessionSummary> chosen) async {
    if (_deleting || chosen.isEmpty) return;
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _StorageDeleteConfirmation(records: chosen),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _deleting = true;
      _partial = null;
    });
    try {
      final result = await _coordinator.deleteSessions(
        chosen.map((s) => s.sessionId),
        widget.gateway,
      );
      if (!mounted) return;
      _selected
        ..clear()
        ..addAll(result.remainingIds);
      _selecting = _selected.isNotEmpty;
      if (_selecting) _partial = (result.deletedIds.length, _selected.length);
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  bool get _recordsReady =>
      _coordinator.hasSessionList && _coordinator.sessionsError == null;

  bool get _actionsEnabled =>
      _recordsReady && !_refreshing && !_deleting && !_coordinator.isBusy;

  bool _canDelete(SessionSummary record) =>
      _coordinator.canDeleteSession(record, widget.gateway);

  Widget _recordRow(SessionSummary record) {
    final allowed = _canDelete(record);
    final selected = _selected.contains(record.sessionId);
    final description = [
      sessionSourceLabel(record),
      formatDuration(record.durationMs),
      if (!allowed)
        record.status.isActive || record.status == SessionStatus.recovering
            ? sessionStatusLabel(record.status)
            : l10n.thisRecordingCannotBeDeletedInIts,
    ].join(' · ');
    return CheckboxListTile(
      key: ValueKey('storage-record-${record.sessionId}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(
        _recordTitle(record),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(description),
      value: selected,
      onChanged: _actionsEnabled && (allowed || selected)
          ? (checked) {
              setState(() {
                _partial = null;
                if (checked == true) {
                  _selected.add(record.sessionId);
                } else {
                  _selected.remove(record.sessionId);
                }
              });
            }
          : null,
    );
  }

  Widget _overview() {
    final strings = context.strings;
    final storage = _coordinator.storage;
    final storageReady =
        !_refreshing &&
        !_deleting &&
        _coordinator.hasStorageOverview &&
        _coordinator.storageError == null;
    final placeholder = _coordinator.storageError != null && !_refreshing
        ? strings.unavailable
        : strings.loading;
    final count = storageReady
        ? storage.sessionCount
        : _recordsReady
        ? _coordinator.sessions.length
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(
            4,
            4,
            4,
            ProductMetrics.gutter,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SettingsSectionTitle(title: strings.momentaiStorage),
              const SizedBox(height: ProductMetrics.compactGap),
              Text(
                storageReady ? formatBytes(storage.appUsedBytes) : placeholder,
                style: Theme.of(context).textTheme.headlineMedium,
              ),
            ],
          ),
        ),
        SettingsGroup(
          indent: SettingsGroup.labelInset,
          children: [
            SettingsNavigationRow(
              icon: Icons.sd_storage_outlined,
              title: strings.availableDeviceStorage,
              value: storageReady
                  ? formatBytes(storage.availableBytes)
                  : placeholder,
            ),
            SettingsNavigationRow(
              icon: Icons.library_music_outlined,
              title: strings.localRecordings,
              value: count?.toString() ?? placeholder,
            ),
          ],
        ),
        if (storageReady && !storage.canStartRecording)
          ListTile(
            leading: Icon(
              Icons.warning_amber_rounded,
              color: context.productColors.tertiary,
            ),
            title: Text(strings.notEnoughSpaceForANewRecording),
            subtitle: Text(
              strings.atLeastOfFreeSpaceIsRequired(
                formatBytes(storage.minimumRequiredBytes),
              ),
            ),
          ),
        if (_coordinator.storageError != null ||
            _coordinator.sessionsError != null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(strings.storageReadError),
                ),
                TextButton(
                  key: const Key('storage-retry'),
                  onPressed: _refreshing || _deleting ? null : _refresh,
                  child: Text(strings.retry),
                ),
              ],
            ),
          ),
        const SizedBox(height: ProductMetrics.groupGap),
        if (_selecting)
          Row(
            children: [
              Expanded(
                child: Text(
                  strings.storageSelectRecordings,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              TextButton(
                key: const Key('storage-selection-cancel'),
                onPressed: _deleting ? null : _toggleSelection,
                child: Text(strings.cancel),
              ),
            ],
          )
        else if (_coordinator.sessions.isNotEmpty)
          FilledButton.tonalIcon(
            key: const Key('storage-manage-recordings'),
            onPressed: _actionsEnabled && _coordinator.sessions.isNotEmpty
                ? _toggleSelection
                : null,
            style: FilledButton.styleFrom(
              backgroundColor: context.productColors.primaryContainer,
              foregroundColor: context.productColors.onPrimaryContainer,
            ),
            icon: const Icon(Icons.checklist_rounded),
            label: Text(strings.storageManageRecordings),
          ),
        if (_recordsReady && _coordinator.sessions.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(strings.noRecordingsYet, textAlign: TextAlign.center),
          ),
      ],
    );
  }

  Widget _deleteAction() {
    final strings = context.strings;
    final chosen = _coordinator.sessions
        .where((s) => _selected.contains(s.sessionId))
        .toList();
    final canSubmit =
        _actionsEnabled && chosen.isNotEmpty && chosen.every(_canDelete);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_partial case (final done, final remaining))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(
                key: const Key('storage-delete-partial'),
                liveRegion: true,
                child: Text(strings.homeDeletePartial(done, remaining)),
              ),
            ),
          FilledButton(
            key: const Key('storage-delete-selected'),
            style: FilledButton.styleFrom(
              foregroundColor: context.productColors.onError,
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: canSubmit ? () => _delete(chosen) : null,
            child: _deleting
                ? const SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    chosen.isEmpty
                        ? strings.storageSelectForDeletion
                        : strings.storageDeleteCount(chosen.length),
                    textAlign: TextAlign.center,
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    return PopScope<void>(
      canPop: !_deleting && !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selecting && !_deleting) _toggleSelection();
      },
      child: Scaffold(
        key: const Key('storage-management-page'),
        appBar: settingsAppBar(context, strings.storageManagement),
        body: SettingsBody(
          child: ListenableBuilder(
            listenable: _coordinator,
            builder: (context, _) {
              final records = _coordinator.sessions;
              return Column(
                children: [
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: _refresh,
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                        itemCount:
                            1 +
                            (_selecting && _recordsReady ? records.length : 0),
                        itemBuilder: (_, index) => index == 0
                            ? _overview()
                            : _recordRow(records[index - 1]),
                      ),
                    ),
                  ),
                  if (_selecting) _deleteAction(),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

String _recordTitle(SessionSummary record) =>
    record.title.trim().isEmpty ? l10n.untitledRecording : record.title;

class _StorageDeleteConfirmation extends StatelessWidget {
  const _StorageDeleteConfirmation({required this.records});
  final List<SessionSummary> records;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        key: const Key('storage-confirm-sheet'),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: records.length + 1,
                  itemBuilder: (_, index) => index == 0
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              strings.homeDeleteSelection,
                              style: context.productSectionTitle,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              '${strings.homeDeleteScope} ${strings.storageChatKept}',
                            ),
                            const SizedBox(height: 12),
                          ],
                        )
                      : Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: ProductMetrics.inlineGap,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _recordTitle(records[index - 1]),
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text(
                                recordConfirmationDetails(records[index - 1]),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                ),
              ),
              const Divider(height: 18),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    key: const Key('storage-cancel-delete'),
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(strings.cancel),
                  ),
                  FilledButton(
                    key: const Key('storage-confirm-delete'),
                    style: FilledButton.styleFrom(
                      foregroundColor: context.productColors.onError,
                      backgroundColor: Theme.of(context).colorScheme.error,
                    ),
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(
                      strings.storageDeleteCount(records.length),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
