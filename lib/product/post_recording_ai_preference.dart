import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

class PostRecordingAiPreference extends ChangeNotifier {
  PostRecordingAiPreference({this.directory = getApplicationSupportDirectory});

  final Future<Directory> Function() directory;
  bool _automatic = false;
  bool get automatic => _automatic;
  Future<void>? _loading;
  Future<void> _pendingWrite = Future.value();

  Future<File> _file() async => File(
    '${(await directory()).path}/MomentAI/preferences/post-recording-ai',
  );

  Future<void> initialize() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final saved = await file.readAsString();
      _automatic = saved == 'automatic';
    } on Exception {
      // A missing directory or unreadable preference must not delay app launch.
      return;
    }
    notifyListeners();
  }

  Future<void> setAutomatic(bool value) {
    final write = _pendingWrite.then((_) async {
      await initialize();
      if (_automatic == value) return;
      final file = await _file();
      await file.parent.create(recursive: true);
      final pending = File('${file.path}.part');
      await pending.writeAsString(value ? 'automatic' : 'ask', flush: true);
      await pending.rename(file.path);
      _automatic = value;
      notifyListeners();
    });
    _pendingWrite = write.catchError((Object _) {});
    return write;
  }
}
