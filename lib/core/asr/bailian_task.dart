import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'bailian_settings.dart';
import 'speech_usage.dart';

typedef BailianSocketFactory = Future<WebSocket> Function(BailianConnection);
typedef BailianSentence =
    void Function(int start, int end, String text, bool finalSentence);

// WebSocket.connect uses an HTTP GET. Keep the upgrade and microphone
// stream on the endpoint the user confirmed, even for same-host redirects.
class _HandshakeClient implements HttpClient {
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 8);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await _client.openUrl(method, url);
    request.followRedirects = false;
    return request;
  }

  @override
  void close({bool force = false}) => _client.close(force: force);

  // This adapter is used exclusively by dart:io's WebSocket handshake.
  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unsupported WebSocket handshake operation');
}

Future<WebSocket> connectBailian(BailianConnection config) async {
  final client = _HandshakeClient();
  try {
    return await WebSocket.connect(
      config.endpoint.toString(),
      headers: {HttpHeaders.authorizationHeader: 'Bearer ${config.key}'},
      customClient: client,
    ).timeout(const Duration(seconds: 8));
  } finally {
    // A successful upgrade has already detached the WebSocket.
    client.close(force: true);
  }
}

/// One uninterrupted interval of microphone PCM. The service clock starts at
/// the first byte sent on this task, including after a pause or reconnection.
class BailianTask {
  BailianTask({
    required this.onReady,
    required this.onSentence,
    required this.onClose,
    this.onUsage,
  });
  final void Function(SpeechUsage)? onUsage;
  final DateTime _startedAt = DateTime.now().toUtc();
  int _sentSamples = 0, _lastSavedSamples = 0;
  int? _reportedSeconds;
  void _publishUsage(SpeechAttemptStatus status) {
    _lastSavedSamples = _sentSamples;
    onUsage?.call(
      SpeechUsage(
        id: _id,
        startedAt: _startedAt,
        sentSamples: _sentSamples,
        reportedSeconds: _reportedSeconds,
        status: status,
      ),
    );
  }

  final void Function() onReady;
  final BailianSentence onSentence;
  final void Function({required bool clean, required bool credentialsRejected})
  onClose;
  final _id = List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  static final _random = Random.secure();
  WebSocket? _socket;
  Timer? _deadline;
  bool _ready = false;
  bool _finishing = false;
  bool _closed = false;
  int? firstSample;
  int sentEnd = 0;
  int finalEnd = 0;
  final done = Completer<void>();
  bool get ready => _ready && !_finishing && !_closed;

  Future<void> open(
    BailianConnection config,
    BailianSocketFactory connect,
  ) async {
    _publishUsage(SpeechAttemptStatus.running);
    _deadline = Timer(const Duration(seconds: 8), abort);
    try {
      final socket = await connect(config);
      if (_closed) {
        await socket.close();
        return;
      }
      _socket = socket;
      socket.pingInterval = const Duration(seconds: 6);
      socket.listen(
        _event,
        onDone: abort,
        onError: (Object _) => abort(),
        cancelOnError: true,
      );
      _command('run-task', {
        'task_group': 'audio',
        'task': 'asr',
        'function': 'recognition',
        'model': config.modelId,
        'parameters': {'format': 'pcm', 'sample_rate': 16000},
        'input': {},
      });
    } catch (e) {
      _close(
        clean: false,
        credentialsRejected: RegExp(r'\b(401|403)\b').hasMatch(e.toString()),
      );
    }
  }

  void _command(String action, Map<String, Object?> payload) {
    _socket!.add(
      jsonEncode({
        'header': {'action': action, 'task_id': _id, 'streaming': 'duplex'},
        'payload': payload,
      }),
    );
  }

  void _event(dynamic raw) {
    if (_closed) return;
    try {
      final msg = jsonDecode(raw as String) as Map;
      final header = msg['header'] as Map;
      if (header['task_id'] != _id) return;
      final payload = msg['payload'];
      if (payload is Map) {
        final usage = payload['usage'];
        // Fun-ASR reports cumulative billed seconds on a final sentence.
        final finalSentence =
            payload['output'] is Map &&
            payload['output']['sentence'] is Map &&
            payload['output']['sentence']['sentence_end'] == true;
        if ((header['event'] == 'task-finished' ||
                (header['event'] == 'result-generated' && finalSentence)) &&
            usage is Map &&
            usage['duration'] is int) {
          final seconds = usage['duration'] as int;
          if (seconds >= 0 && seconds > (_reportedSeconds ?? -1)) {
            _reportedSeconds = seconds;
            _publishUsage(SpeechAttemptStatus.running);
          }
        }
      }
      switch (header['event']) {
        case 'task-started':
          if (_ready || _finishing) return;
          _deadline?.cancel();
          _ready = true;
          onReady();
        case 'result-generated':
          final base = firstSample;
          final sentence = msg['payload']?['output']?['sentence'];
          if (sentence is! Map ||
              sentence['heartbeat'] == true ||
              base == null) {
            return;
          }
          final text = sentence['text'];
          final beginMs = sentence['begin_time'];
          if (text is! String ||
              text.trim().isEmpty ||
              beginMs is! int ||
              beginMs < 0) {
            return;
          }
          final start = base + beginMs * 16;
          final isFinal = sentence['sentence_end'] == true;
          final endMs = sentence['end_time'];
          if (isFinal && endMs is! int) return;
          final end = endMs is int ? min(base + endMs * 16, sentEnd) : sentEnd;
          if (end <= start || start < finalEnd) return;
          if (isFinal) finalEnd = end;
          onSentence(start, end, text.trim(), isFinal);
        case 'task-finished':
          _close(clean: _finishing);
        case 'task-failed':
          _close(
            clean: false,
            credentialsRejected: {
              'InvalidApiKey',
              'AccessDenied',
              'InvalidParameter',
              'ModelNotFound',
              'Arrearage',
            }.contains(header['error_code']),
          );
      }
    } catch (_) {
      abort();
    }
  }

  bool send(int start, Uint8List bytes) {
    if (!ready) return false;
    try {
      _socket!.add(bytes);
      _sentSamples += bytes.length ~/ 2;
      if (_sentSamples - _lastSavedSamples >= 5 * 16000) {
        _publishUsage(SpeechAttemptStatus.running);
      }
      firstSample ??= start;
      sentEnd = start + bytes.length ~/ 2;
      return true;
    } catch (_) {
      abort();
      return false;
    }
  }

  void finish() {
    if (_closed || _finishing) return;
    if (!_ready) {
      abort();
      return;
    }
    _finishing = true;
    try {
      _deadline = Timer(const Duration(seconds: 4), abort);
      _command('finish-task', {'input': {}});
    } catch (_) {
      abort();
    }
  }

  void abort() => _close(clean: false);

  void _close({required bool clean, bool credentialsRejected = false}) {
    if (_closed) return;
    _closed = true;
    _deadline?.cancel();
    unawaited(_socket?.close().catchError((Object _) => null));
    _publishUsage(
      clean ? SpeechAttemptStatus.complete : SpeechAttemptStatus.failed,
    );
    onClose(clean: clean, credentialsRejected: credentialsRejected);
    done.complete();
  }
}
