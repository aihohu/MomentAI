import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/asr/bailian_task.dart';
import 'package:momentai/core/asr/speech_usage.dart';

class _Socket extends Fake implements WebSocket {
  @override
  Duration? pingInterval;
  final input = StreamController<dynamic>();
  bool rejectWrites = false;

  @override
  void add(dynamic data) {
    if (rejectWrites) throw StateError('private fixture details');
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => input.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Future<void> close([int? code, String? reason]) => input.close();
}

void main() {
  final target = BailianConnection(
    Uri.parse(defaultBailianEndpoint),
    'synthetic',
  );
  late _Socket socket;
  late BailianTask task;
  late List<SpeechUsage> receipts;
  late bool rejected;

  setUp(() {
    socket = _Socket();
    receipts = [];
    task = BailianTask(
      onUsage: receipts.add,
      onReady: () {},
      onSentence: (_, _, _, _) {},
      onClose: ({required clean, required credentialsRejected}) {
        rejected = credentialsRejected;
      },
    );
  });

  void emit(String event, [String? code]) => socket.input.add(
    jsonEncode({
      'header': {
        'task_id': receipts.first.id,
        'event': event,
        'error_code': ?code,
        'error_message': 'private fixture details',
      },
    }),
  );

  for (final (code, expected, reject) in [
    ('InvalidApiKey', SpeechFailureCode.invalidApiKey, true),
    ('Throttling', SpeechFailureCode.throttling, false),
    ('private fixture details', null, false),
  ]) {
    test('service error ${expected?.name ?? "unknown"} is sanitized', () async {
      await task.open(target, (_) async => socket);
      emit('task-failed', code);
      await task.done.future;
      final receipt = receipts.last;
      expect(receipt.failure?.reason, SpeechFailureReason.service);
      expect(receipt.failure?.stage, SpeechStage.starting);
      expect(receipt.failure?.code, expected);
      expect(rejected, reject);
      expect(jsonEncode(receipt.toJson()), isNot(contains('private')));
      final root = await Directory.systemTemp.createTemp('speech-diagnostics-');
      addTearDown(() => root.delete(recursive: true));
      await SpeechUsageStore.save(root.path, receipt);
      final saved = await SpeechUsageStore.read(root.path).single;
      expect(saved.toJson(), receipt.toJson());
    });
  }

  test(
    'stopping before startup is distinct from a transport failure',
    () async {
      final pending = Completer<WebSocket>();
      final open = task.open(target, (_) => pending.future);
      task.finish();
      pending.completeError(const SocketException('private failure'));
      await open;
      expect(receipts, hasLength(2));
      expect(receipts.last.failure?.reason, SpeechFailureReason.cancelled);
      expect(receipts.last.failure?.stage, SpeechStage.connecting);
      expect(rejected, isFalse);
    },
  );

  test('timeouts do not record exception messages', () async {
    await task.open(
      target,
      (_) async => throw TimeoutException('private details'),
    );
    expect(receipts.last.failure?.reason, SpeechFailureReason.timeout);
    expect(receipts.last.failure?.stage, SpeechStage.connecting);
    expect(jsonEncode(receipts.last.toJson()), isNot(contains('private')));
  });

  test('only the HTTP status is retained from a rejected handshake', () async {
    await task.open(
      target,
      (_) async => throw const WebSocketException('private host 401', 403),
    );
    expect(rejected, isTrue);
    expect(receipts.last.failure?.code, SpeechFailureCode.http403);
    expect(jsonEncode(receipts.last.toJson()), isNot(contains('private')));
  });

  test('a malformed response never persists the response body', () async {
    await task.open(target, (_) async => socket);
    socket.input.add('private response');
    await task.done.future;
    expect(receipts.last.failure?.reason, SpeechFailureReason.invalidResponse);
    expect(jsonEncode(receipts.last.toJson()), isNot(contains('private')));
  });

  test(
    'failed sends do not count rejected audio or duplicate receipts',
    () async {
      await task.open(target, (_) async => socket);
      emit('task-started');
      await Future<void>.delayed(Duration.zero);
      socket.rejectWrites = true;
      expect(task.send(0, Uint8List(3200)), isFalse);
      expect(task.send(0, Uint8List(3200)), isFalse);
      await task.done.future;
      expect(receipts, hasLength(2));
      expect(receipts.last.sentSamples, 0);
      expect(receipts.last.failure?.reason, SpeechFailureReason.send);
      expect(receipts.last.failure?.stage, SpeechStage.streaming);
      expect(jsonEncode(receipts.last.toJson()), isNot(contains('private')));
    },
  );

  test(
    'socket error while draining is distinct from service rejection',
    () async {
      await task.open(target, (_) async => socket);
      emit('task-started');
      await Future<void>.delayed(Duration.zero);
      task.finish();
      socket.input.addError(const SocketException('private failure'));
      await task.done.future;
      expect(receipts.last.failure?.reason, SpeechFailureReason.socketError);
      expect(receipts.last.failure?.stage, SpeechStage.finishing);
      expect(rejected, isFalse);
    },
  );
}
