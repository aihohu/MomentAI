import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/system/product_system_gateway.dart';
import '../../l10n/app_localization.dart';
import '../app_coordinator.dart';
import '../product_theme.dart';
import '../widgets/settings_navigation_row.dart';

class PrivacyPermissionsPage extends StatefulWidget {
  const PrivacyPermissionsPage({super.key, required this.coordinator});

  final AppCoordinator coordinator;

  @override
  State<PrivacyPermissionsPage> createState() => _PrivacyPermissionsPageState();
}

class _PrivacyPermissionsPageState extends State<PrivacyPermissionsPage> {
  bool _checking = false;
  bool _openingSettings = false;
  ProductPermission? _requested;

  AppCoordinator get _coordinator => widget.coordinator;
  bool get _busy =>
      _checking ||
      _openingSettings ||
      _coordinator.requestingPermission ||
      _requested != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() => _checking = true);
    try {
      await _coordinator.refreshSystemOverview();
    } catch (_) {
      // The coordinator exposes read errors beside the permission states.
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _request(ProductPermission permission) async {
    if (_busy || _coordinator.systemError != null) return;
    setState(() => _requested = permission);
    try {
      await _coordinator.requestPermission(permission);
    } catch (_) {
      if (mounted && _coordinator.systemError == null) {
        _showFailure(context.strings.couldNotRequestPermissionTryAgainShortly);
      }
    } finally {
      if (mounted) setState(() => _requested = null);
    }
  }

  Future<void> _openSettings() async {
    if (_busy) return;
    setState(() => _openingSettings = true);
    try {
      await _coordinator.openSystemSettings();
    } catch (_) {
      if (mounted) {
        _showFailure(context.strings.couldNotOpenSystemSettingsTryAgain);
      }
    } finally {
      if (mounted) setState(() => _openingSettings = false);
    }
  }

  void _showFailure(String message) {
    if (ModalRoute.isCurrentOf(context) == true) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final bodyStyle = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(height: 1.6);
    return Scaffold(
      key: const Key('privacy-permissions-page'),
      appBar: settingsAppBar(context, strings.privacyPermissions),
      body: SettingsBody(
        child: ListenableBuilder(
          listenable: _coordinator,
          builder: (context, _) {
            final system = _coordinator.system;
            final failed = _coordinator.systemError != null;
            final unknown =
                system.microphonePermission ==
                    ProductPermissionStatus.unknown ||
                system.cameraPermission == ProductPermissionStatus.unknown;
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                key: const Key('privacy-permissions-list'),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  SettingsGroup(
                    title: strings.privacyDevicePermissions,
                    children: [
                      _permissionRow(
                        ProductPermission.microphone,
                        system.microphonePermission,
                      ),

                      _permissionRow(
                        ProductPermission.camera,
                        system.cameraPermission,
                      ),
                    ],
                  ),
                  if (failed || (unknown && !_checking))
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const Key('privacy-retry'),
                        onPressed: _busy ? null : _refresh,
                        icon: const Icon(Icons.refresh, size: 18),
                        label: Text(strings.readPermissionsAgain),
                      ),
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const Key('privacy-system-settings'),
                      onPressed: _busy ? null : _openSettings,
                      icon: const Icon(
                        Icons.open_in_new_rounded,
                        size: ProductMetrics.iconSmall,
                      ),
                      label: Text(strings.privacyOpenSystemSettings),
                    ),
                  ),
                  const SizedBox(height: ProductMetrics.gutter),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ProductMetrics.itemGap,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            strings.privacyRecordingAndSending,
                            style: context.productSectionTitle,
                          ),
                        ),
                        const SizedBox(height: ProductMetrics.inlineGap),
                        Text(
                          strings.recordingsAreSavedOnThisDeviceBy,
                          style: bodyStyle,
                        ),
                        const SizedBox(height: ProductMetrics.itemGap),
                        Text(
                          strings
                              .informParticipantsAndObtainConsentBeforeRecording,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: context.productColors.onSurfaceVariant,
                              ),
                        ),
                        const Divider(height: ProductMetrics.groupGap),
                        Semantics(
                          header: true,
                          child: Text(
                            strings.privacyAiSending,
                            style: context.productSectionTitle,
                          ),
                        ),
                        const SizedBox(height: ProductMetrics.inlineGap),
                        Text(strings.privacyAiContext, style: bodyStyle),
                        const SizedBox(height: ProductMetrics.itemGap),
                        Text(strings.privacyAutomaticSummary, style: bodyStyle),
                        const SizedBox(height: ProductMetrics.itemGap),
                        Text(strings.privacyModelSwitch, style: bodyStyle),
                        const SizedBox(height: ProductMetrics.itemGap),
                        Text(strings.privacyChatDictation, style: bodyStyle),
                      ],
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

  Widget _permissionRow(
    ProductPermission permission,
    ProductPermissionStatus status,
  ) {
    final strings = context.strings;
    final mic = permission == ProductPermission.microphone;
    final failed = _coordinator.systemError != null;
    final effective = failed ? ProductPermissionStatus.unknown : status;
    final requesting = _requested == permission;
    final statusText = requesting
        ? strings.waitingForPermission
        : switch (effective) {
            ProductPermissionStatus.authorized => strings.allowed,
            ProductPermissionStatus.notDetermined => strings.askWhenUsed,
            ProductPermissionStatus.notGranted => strings.notAllowed,
            ProductPermissionStatus.denied => strings.denied,
            ProductPermissionStatus.restricted => strings.restrictedByDevice,
            ProductPermissionStatus.unavailable => strings.unavailable,
            ProductPermissionStatus.unknown =>
              failed
                  ? strings.couldNotRead
                  : _checking
                  ? strings.loading797
                  : strings.unknownStatus,
          };
    final grant = effective.canRequest && !requesting;
    final onTap = grant && !_busy ? () => _request(permission) : null;
    return Semantics(
      container: true,
      button: grant,
      enabled: grant ? onTap != null : null,
      child: InkWell(
        key: Key('product-${permission.name}-permission'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                spacing: ProductMetrics.inlineGap,
                overflowSpacing: ProductMetrics.compactGap,
                children: [
                  Text(
                    mic ? strings.microphone : strings.camera,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    statusText,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: effective == ProductPermissionStatus.authorized
                          ? context.productColors.primary
                          : context.productColors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ProductMetrics.compactGap),
              OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                spacing: ProductMetrics.inlineGap,
                overflowSpacing: ProductMetrics.compactGap,
                children: [
                  Text(
                    mic
                        ? strings.usedToRecordAudio
                        : strings.usedToTakePhotosAndAttachThem,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: context.productColors.onSurfaceVariant,
                    ),
                  ),
                  if (grant)
                    Text(
                      strings.allowAccess,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: onTap == null
                            ? context.productColors.onSurfaceVariant
                            : context.productColors.primary,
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
