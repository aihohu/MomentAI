import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

class FakeBailianSocket extends Fake implements WebSocket {
  @override
  Duration? pingInterval;
  final input = StreamController<dynamic>();
  String? id;
  final audio = <int>[];
  bool start = true;
  @override
  void add(dynamic data) {
    if (data is Uint8List) {
      audio.add(data.first);
      return;
    }
    final header = jsonDecode(data as String)['header'];
    id = header['task_id'];
    if (header['action'] == 'run-task') {
      if (start) event('task-started');
    } else {
      event('task-finished');
    }
  }

  void event(String type, {String? code, Map? sentence}) => input.add(
    jsonEncode({
      'header': {'event': type, 'task_id': id, 'error_code': ?code},
      'payload': {
        if (sentence != null) 'output': {'sentence': sentence},
      },
    }),
  );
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
