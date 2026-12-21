import 'package:flutter/services.dart';

import '../../domain/session/session_summary.dart';
import '../../l10n/app_localization.dart';

class AudioImportPreview {
  AudioImportPreview.fromMap(Map<Object?, Object?> values)
    : token = values['token'] as String,
      name = values['name'] as String,
      durationMs = values['durationMs'] as int,
      bytes = values['bytes'] as int,
      duplicate = values['duplicate'] == true;

  final String token;
  final String name;
  final int durationMs;
  final int bytes;
  final bool duplicate;
}

class AudioImportGateway {
  const AudioImportGateway();
  static const _channel = MethodChannel('org.hohu.momentai.product/transfer');

  Future<AudioImportPreview?> pick() async {
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      'pickAudioImport',
    );
    return map == null ? null : AudioImportPreview.fromMap(map);
  }

  Future<SessionSummary> save(String token, String title) async {
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      'commitAudioImport',
      {'token': token, 'title': title},
    );
    if (map == null) throw StateError('Missing imported recording.');
    return SessionSummary.fromMap(map);
  }

  Future<({bool playing, int position})> playback({
    String? token,
    bool playing = false,
    int? position,
  }) async {
    final map = await _channel.invokeMapMethod<Object?, Object?>(
      token == null ? 'audioPreviewState' : 'audioAudition',
      token == null
          ? null
          : {'token': token, 'playing': playing, 'positionMs': ?position},
    );
    return (
      playing: map?['playing'] == true,
      position: map?['positionMs'] as int? ?? 0,
    );
  }

  Future<double?> progress() => _channel.invokeMethod<double>('audioProgress');
  Future<void> interrupt() =>
      _channel.invokeMethod<void>('interruptAudioImport');
  Future<void> discard() => _channel.invokeMethod<void>('discardAudioImport');
}

String audioImportError(Object error) => switch (error) {
  PlatformException(code: 'transfer_busy') => l10n.transferBusy,
  PlatformException(code: 'recording_active') => l10n.transferRecordingActive,
  PlatformException(code: 'transfer_unavailable') => l10n.transferUnavailable,
  PlatformException(code: 'audioInvalidTitle') => l10n.audioInvalidTitle,
  PlatformException(
    code: 'audioCancelled' || 'transfer_closed' || 'transfer_cancelled',
  ) =>
    l10n.audioImportCancelled,
  PlatformException(code: 'audioSpace' || 'transfer_space') =>
    l10n.audioImportNoSpace,
  PlatformException(code: 'audioExpired' || 'transfer_expired') =>
    l10n.audioImportExpired,
  _ => l10n.audioImportUnreadable,
};
