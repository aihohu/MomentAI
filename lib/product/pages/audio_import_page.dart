import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/session/audio_import_gateway.dart';
import '../../domain/session/session_summary.dart';
import '../../l10n/app_localization.dart';
import '../product_formatters.dart';

class AudioImportPage extends StatefulWidget {
  const AudioImportPage({super.key, this.gateway = const AudioImportGateway()});
  final AudioImportGateway gateway;

  @override
  State<AudioImportPage> createState() => _AudioImportPageState();
}

class _AudioImportPageState extends State<AudioImportPage>
    with WidgetsBindingObserver {
  final _title = TextEditingController();
  bool _invalidTitle = false;
  AudioImportPreview? _preview;
  Timer? _timer;
  Future<void>? _polling;
  String? _error;
  bool _busy = false;
  bool _saving = false;
  bool _playing = false;
  bool _playerBusy = false;
  bool _scrubbing = false;
  bool _finished = false;
  double _progress = 0;
  int _position = 0;

  @override
  void initState() {
    super.initState();
    _gateway = widget.gateway;
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pick();
    });
  }

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 350), (_) {
      if (_polling != null || _scrubbing || _playerBusy) return;
      _polling = _poll().whenComplete(() => _polling = null);
    });
  }

  Future<void> _poll() async {
    try {
      if (_busy) {
        final value = await widget.gateway.progress();
        if (mounted && _busy && value != null) {
          setState(() => _progress = value.clamp(0, 1));
        }
      } else if (_playing) {
        final state = await widget.gateway.playback();
        if (mounted && !_scrubbing && !_playerBusy && !_busy) {
          setState(() {
            _playing = state.playing;
            _position = state.position;
          });
          if (!_playing) _timer?.cancel();
        }
      }
    } on PlatformException {
      /* A closing picker or player can finish before the next tick. */
    }
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = 0;
    });
    _startPolling();
    try {
      final preview = await widget.gateway.pick();
      if (!mounted) return;
      _preview = preview;
      if (preview == null) {
        _pop(null);
        return;
      }
      final stem = preview.name.replaceFirst(RegExp(r'\.[^.]+$'), '').trim();
      _title.text = (stem.isEmpty ? l10n.importAudioFile : stem).characters
          .take(120)
          .toString();
    } catch (error) {
      if (mounted) _error = audioImportError(error);
    } finally {
      _timer?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _audition(bool play, [int? position]) async {
    final preview = _preview;
    if (preview == null || _busy || _playerBusy) return;
    setState(() => _playerBusy = true);
    try {
      await _polling;
      final state = await widget.gateway.playback(
        token: preview.token,
        playing: play,
        position: position,
      );
      if (!mounted) return;
      setState(() {
        _playing = state.playing;
        _position = position ?? state.position;
        _error = null;
      });
      if (_playing) {
        _startPolling();
      } else {
        _timer?.cancel();
      }
    } catch (error) {
      if (mounted) setState(() => _error = audioImportError(error));
    } finally {
      if (mounted) setState(() => _playerBusy = false);
    }
  }

  void _pop(SessionSummary? session) {
    _finished = session != null;
    setState(() => _busy = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context, session);
    });
  }

  Future<void> _save() async {
    final preview = _preview;
    if (preview == null || _busy || _playerBusy || _title.text.trim().isEmpty) {
      return;
    }
    setState(() {
      _invalidTitle = false;
      _saving = true;
      _busy = true;
      _playing = false;
      _error = null;
      _progress = 0;
    });
    _timer?.cancel();
    try {
      await _polling;
      _startPolling();
      final session = await widget.gateway.save(
        preview.token,
        _title.text.trim(),
      );
      if (mounted) _pop(session);
    } catch (error) {
      if (mounted) {
        if (error is PlatformException && error.code == 'audioInvalidTitle') {
          setState(() => _invalidTitle = true);
          return;
        }
        setState(() {
          _preview = null;
          _position = 0;
          _error = error is PlatformException && error.code == 'audioCancelled'
              ? l10n.audioImportCancelled
              : audioImportError(error);
        });
      }
    } finally {
      _timer?.cancel();
      if (mounted) {
        setState(() {
          _busy = false;
          _saving = false;
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _playing) {
      unawaited(_audition(false));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    if (!_finished) unawaited(_discard());
    _title.dispose();
    super.dispose();
  }

  Future<void> _discard() async {
    try {
      await _polling;
      await _gateway.discard();
    } on PlatformException {
      /* The native bridge also clears abandoned staging on the next import. */
    }
  }

  late final AudioImportGateway _gateway;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final preview = _preview;
    return PopScope(
      canPop: !_busy && !_playerBusy,
      child: Scaffold(
        appBar: AppBar(title: Text(strings.importAudioFile)),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (_busy) ...[
                LinearProgressIndicator(
                  value: _progress > 0 ? _progress : null,
                ),
                const SizedBox(height: 12),
                Text(
                  _saving
                      ? strings.audioImportSaving
                      : strings.audioImportPreparing,
                ),
                TextButton(
                  onPressed: widget.gateway.interrupt,
                  child: Text(strings.cancel),
                ),
              ] else if (preview != null) ...[
                Text(
                  preview.name,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  '${formatDuration(preview.durationMs)}  ·  ${formatBytes(preview.bytes)}',
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    IconButton(
                      key: const Key('audio-audition'),
                      tooltip: _playing
                          ? strings.pausePlayback
                          : strings.audioAudition,
                      onPressed: _playerBusy
                          ? null
                          : () => _audition(
                              !_playing,
                              !_playing && _position >= preview.durationMs
                                  ? 0
                                  : null,
                            ),
                      icon: Icon(
                        _playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                    ),
                    Expanded(
                      child: Slider(
                        value: _position
                            .clamp(0, preview.durationMs)
                            .toDouble(),
                        max: preview.durationMs
                            .clamp(1, double.maxFinite)
                            .toDouble(),
                        semanticFormatterCallback: (v) =>
                            formatDuration(v.round()),
                        onChangeStart: (_) => _scrubbing = true,
                        onChanged: _playerBusy
                            ? null
                            : (v) => setState(() => _position = v.round()),
                        onChangeEnd: (v) {
                          _scrubbing = false;
                          _audition(_playing, v.round());
                        },
                      ),
                    ),
                    Text(formatDuration(_position)),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const Key('audio-import-title'),
                  controller: _title,
                  maxLength: 120,
                  onChanged: (_) => setState(() => _invalidTitle = false),
                  decoration: InputDecoration(
                    errorText: _invalidTitle ? strings.audioInvalidTitle : null,
                    errorMaxLines: 4,
                    counterText: _invalidTitle ? '' : null,
                    labelText: strings.audioRecordTitle,
                  ),
                ),
                if (preview.duplicate) Text(strings.audioImportDuplicate),
                const SizedBox(height: 8),
                FilledButton(
                  key: const Key('save-audio-import'),
                  onPressed: _title.text.trim().isEmpty || _playerBusy
                      ? null
                      : _save,
                  child: Text(
                    preview.duplicate
                        ? strings.saveACopyAndOpen
                        : strings.importAndOpen,
                  ),
                ),
              ] else
                OutlinedButton(
                  onPressed: _pick,
                  child: Text(strings.chooseAnotherFile),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(_error!, semanticsLabel: _error),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
