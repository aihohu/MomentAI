import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_recording.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/capture/capture_gateway.dart';
import 'package:momentai/core/models/local_model_manager.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/core/session/session_repository.dart';
import 'package:momentai/core/session/session_transfer_gateway.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/l10n/language_controller.dart';
import 'package:momentai/product/ai_services.dart';
import 'package:momentai/product/appearance_preference.dart';
import 'package:momentai/product/post_recording_ai_preference.dart';
import 'package:momentai/product/product_shell.dart';
import 'package:momentai/product/product_theme.dart';

import 'ai.dart';
import 'experience.dart';
import 'transfer.dart';

class _TestPostPreference extends PostLanguagePreference {
  @override
  Future<PostLanguage> read() async => PostLanguage.auto;
}

Widget productTestApp(
  SessionRepository repository,
  CaptureGateway capture, {
  SessionExperienceGateway? experience,
  ProductSystemGateway? system,
  WidgetBuilder? diagnosticsBuilder,
  SessionTransferGateway? transfer,
  LocalModelManager? localModelManager,
  ValueNotifier<bool>? backgroundModelWorkActivity,
  BailianRecording? bailian,
  AiServices? aiServices,
  ThemeData? theme,
  AppearancePreference? appearancePreference,
  PostRecordingAiPreference? postRecordingAiPreference,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  locale: applicationLocale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  theme: theme ?? buildProductTheme(),
  home: MomentAIProductShell(
    appearancePreference: appearancePreference,
    postRecordingAiPreference: postRecordingAiPreference,
    aiServices:
        aiServices ??
        AiServices(
          credentials: ShellCredentials(),
          provider: UnusedProvider(),
          documentStore: (_) => ShellAiDocument(),
          chatDocumentStore: ShellAiDocument(),
        ),
    bailian: bailian,
    postPreference: _TestPostPreference(),
    captureGateway: capture,
    sessionRepository: repository,
    sessionExperienceGateway: experience ?? FakeSessionExperienceGateway(),
    systemGateway: system ?? FakeProductSystemGateway(),
    diagnosticsBuilder: diagnosticsBuilder,
    transferGateway: transfer ?? FakeTransferGateway(),
    localModelManager: localModelManager,
    backgroundModelWorkActivity: backgroundModelWorkActivity,
  ),
);

class FakeProductSystemGateway implements ProductSystemGateway {
  FakeProductSystemGateway({
    this.microphonePermission = ProductPermissionStatus.authorized,
    this.cameraPermission = ProductPermissionStatus.authorized,
  });

  ProductPermissionStatus microphonePermission;
  ProductPermissionStatus cameraPermission;
  Object? overviewError;
  var openSettingsCount = 0;
  Object? openSettingsError;
  final requestedPermissions = <ProductPermission>[];
  ProductPermissionStatus requestOutcome = ProductPermissionStatus.authorized;
  Future<void>? requestCompletion;

  @override
  Future<void> requestPermission(ProductPermission permission) async {
    requestedPermissions.add(permission);
    await requestCompletion;
    if (permission == ProductPermission.microphone) {
      microphonePermission = requestOutcome;
    } else {
      cameraPermission = requestOutcome;
    }
  }

  @override
  Future<ProductSystemOverview> overview() async {
    if (overviewError != null) throw overviewError!;
    return ProductSystemOverview(
      microphonePermission: microphonePermission,
      cameraPermission: cameraPermission,
      appVersion: '1.0.0',
      buildNumber: '1',
      modelId: 'sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30',
    );
  }

  @override
  Future<void> openSystemSettings() async {
    openSettingsCount += 1;
    if (openSettingsError != null) throw openSettingsError!;
  }
}

class MemoryLanguagePreferences implements LanguagePreferenceStore {
  String? language;
  @override
  Future<String?> read() async => language;
  @override
  Future<void> write(String value) async {
    language = value;
  }
}
