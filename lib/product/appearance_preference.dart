import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

class AppearancePreference extends ChangeNotifier {
  AppearancePreference({this.directory = getApplicationSupportDirectory});

  final Future<Directory> Function() directory;
  ThemeMode _mode = ThemeMode.system;
  ThemeMode get mode => _mode;
  Future<void>? _loading;
  Future<void> _pendingWrite = Future.value();

  Future<File> _file() async =>
      File('${(await directory()).path}/MomentAI/preferences/appearance');

  Future<void> initialize() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final saved = await file.readAsString();
      _mode = ThemeMode.values.asNameMap()[saved] ?? ThemeMode.system;
    } on Exception {
      // A missing directory or unreadable preference must not delay app launch.
      return;
    }
    notifyListeners();
  }

  Future<void> select(ThemeMode mode) {
    final write = _pendingWrite.then((_) async {
      await initialize();
      if (_mode == mode) return;
      final file = await _file();
      await file.parent.create(recursive: true);
      final pending = File('${file.path}.part');
      await pending.writeAsString(mode.name, flush: true);
      await pending.rename(file.path);
      _mode = mode;
      notifyListeners();
    });
    _pendingWrite = write.catchError((Object _) {});
    return write;
  }
}
