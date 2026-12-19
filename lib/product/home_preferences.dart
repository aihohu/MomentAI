import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Device-local list ordering and position of the recording shortcut.
class HomePreferences extends ChangeNotifier {
  HomePreferences({this.directory = getApplicationSupportDirectory});

  final Future<Directory> Function() directory;
  final Set<String> _pinned = {};
  bool _showRecorder = true;
  bool _recorderOnLeft = false;
  double _recorderY = 1;
  bool _disposed = false;
  Future<void>? _loading;
  Future<void> _pendingWrite = Future.value();

  bool get showRecorder => _showRecorder;
  bool get recorderOnLeft => _recorderOnLeft;
  double get recorderY => _recorderY;
  bool isPinned(String id) => _pinned.contains(id);
  Iterable<String> get pinnedIds => _pinned.toList(growable: false).reversed;

  Future<File> _file() async =>
      File('${(await directory()).path}/MomentAI/preferences/home.json');

  Future<void> initialize() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final data = jsonDecode(await f.readAsString());
      if (data is! Map<String, dynamic>) return;
      final pins = data['pinned'];
      if (pins is List) _pinned.addAll(pins.whereType<String>());
      _showRecorder = data['showRecorder'] != false;
      _recorderOnLeft = data['recorderOnLeft'] == true;
      if (data['recorderY'] case final num y when y.isFinite) {
        _recorderY = y.clamp(0, 1).toDouble();
      }
      if (!_disposed) notifyListeners();
    } on MissingPluginException {
      return;
    } on FileSystemException {
      return;
    } on FormatException {
      return;
    }
  }

  Future<void> setPinned(String id, bool pinned) =>
      _update(pinId: id, pinned: pinned);
  Future<void> setShowRecorder(bool visible) => _update(showRecorder: visible);
  Future<void> moveRecorder({required bool left, required double y}) =>
      _update(recorderOnLeft: left, recorderY: y.clamp(0, 1).toDouble());

  Future<void> _update({
    String? pinId,
    bool? pinned,
    bool? showRecorder,
    bool? recorderOnLeft,
    double? recorderY,
  }) {
    final operation = _pendingWrite.then((_) async {
      await initialize();
      final pins = Set.of(_pinned);
      if (pinId != null) {
        if (pinned == true) {
          pins.add(pinId);
        } else {
          pins.remove(pinId);
        }
      }
      final show = showRecorder ?? _showRecorder;
      final left = recorderOnLeft ?? _recorderOnLeft;
      final y = recorderY ?? _recorderY;
      final f = await _file();
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.part');
      await tmp.writeAsString(
        jsonEncode({
          'pinned': pins.toList(),
          'showRecorder': show,
          'recorderOnLeft': left,
          'recorderY': y,
        }),
        flush: true,
      );
      await tmp.rename(f.path);
      _pinned
        ..clear()
        ..addAll(pins);
      _showRecorder = show;
      _recorderOnLeft = left;
      _recorderY = y;
      if (!_disposed) notifyListeners();
    });
    _pendingWrite = operation.catchError((Object _) {});
    return operation;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
