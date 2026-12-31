import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/bailian_settings.dart';
import 'package:momentai/core/asr/bailian_task.dart';
import 'package:momentai/core/asr/speech_usage.dart';
import 'package:momentai/core/asr/word_timing.dart';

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
  late List<(int, int, String)> sentences;
  late bool rejected;

  setUp(() {
    socket = _Socket();
    receipts = [];
    sentences = [];
    task = BailianTask(
      recordingId: 'live-record',
      onUsage: receipts.add,
      onReady: () {},
      onSentence: (start, end, text, isFinal) {
        if (isFinal) sentences.add((start, end, text));
      },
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

  test(
    'final live words use the current socket origin and exact text',
    () async {
      await task.open(target, (_) async => socket);
      emit('task-started');
      await Future<void>.delayed(Duration.zero);
      expect(task.send(32000, Uint8List(32000)), isTrue);
      void row(bool finalRow) {
        socket.input.add(
          jsonEncode({
            'header': {
              'event': 'result-generated',
              'task_id': receipts.first.id,
            },
            'payload': {
              'output': {
                'sentence': {
                  'begin_time': 100,
                  'end_time': 920,
                  'sentence_end': finalRow,
                  'text': 'first, second.',
                  'words': [
                    {
                      'text': 'first',
                      'begin_time': 100,
                      'end_time': 400,
                      'punctuation': ',',
                    },
                    {'text': 'second', 'begin_time': 730, 'end_time': 900},
                    {
                      'text': '',
                      'punctuation': '.',
                      'begin_time': 900,
                      'end_time': 920,
                    },
                  ],
                },
              },
            },
          }),
        );
      }

      WordStarts lookup() => LiveWordTiming.recent.read(
        'live-record',
        33600,
        46720,
        'first, second.',
      );
      row(false);
      await Future<void>.delayed(Duration.zero);
      expect(lookup(), isEmpty);
      row(true);
      await Future<void>.delayed(Duration.zero);
      expect(lookup(), {0: 33600, 7: 43680});
      task.finish();
      emit('task-finished');
      await task.done.future;
    },
  );

  test('a final without a sentence end uses the last timed word', () async {
    await task.open(
      BailianConnection(
        target.endpoint,
        target.key,
        modelId: bailianParaformerModel,
      ),
      (_) async => socket,
    );
    emit('task-started');
    await Future<void>.delayed(Duration.zero);
    expect(task.send(32000, Uint8List(32000)), isTrue);
    void result(int start, int? end, Object? words) {
      socket.input.add(
        jsonEncode({
          'header': {'event': 'result-generated', 'task_id': receipts.first.id},
          'payload': {
            'output': {
              'sentence': {
                'begin_time': start,
                'end_time': end,
                'sentence_end': true,
                'text': 'segment $start',
                'words': words,
              },
            },
          },
        }),
      );
    }

    result(0, null, []);
    result(10, null, 'invalid');
    result(20, null, [
      {'end_time': 10},
    ]);
    result(40, null, [
      {'end_time': 1200},
    ]);
    for (var i = 0; i < 2; i++) {
      result(170, null, [
        {'begin_time': 170, 'end_time': 295},
        {'begin_time': 711, 'end_time': 920},
      ]);
    }
    result(920, 980, [
      {'end_time': 1000},
    ]);
    await Future<void>.delayed(Duration.zero);
    task.finish();
    emit('task-finished');
    await task.done.future;
    expect(sentences, [
      (34720, 46720, 'segment 170'),
      (46720, 47680, 'segment 920'),
    ]);
    expect(receipts.last.status, SpeechAttemptStatus.complete);
  });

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

  test(
    'workspace digits in a lookup failure do not block reconnection',
    () async {
      const host = 'ws-401.cn-beijing.maas.aliyuncs.com';
      await task.open(
        target,
        (_) async => throw const SocketException("Failed host lookup: '$host'"),
      );
      expect(rejected, isFalse);
      expect(receipts.last.failure?.reason, SpeechFailureReason.connection);
      expect(receipts.last.failure?.code, isNull);
      expect(jsonEncode(receipts.last.toJson()), isNot(contains(host)));
    },
  );

  test('legacy handshake errors keep only the explicit HTTP status', () async {
    await task.open(
      target,
      (_) async => throw const WebSocketException(
        "Connection to 'ws-401.cn-beijing.maas.aliyuncs.com' failed, HTTP status code: 403",
      ),
    );
    expect(rejected, isTrue);
    expect(receipts.last.failure?.code, SpeechFailureCode.http403);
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
