import 'dart:io';

/// Per-record provenance only. No manual title is duplicated, and the marker
/// lives outside the portable database, next to the local AI workspace.
class RecordingTitleOrigins {
  RecordingTitleOrigins({required this.persistent});

  final bool persistent;
  final _memory = <String, String>{};
  static const manual = 'manual';

  File _file(String directory) => File('$directory/title_origin_v1');

  Future<void> remember(String directory, String? generated) async {
    if (directory.isEmpty) return;
    final value = generated ?? manual;
    if (!persistent) {
      _memory[directory] = value;
      return;
    }
    final marker = _file(directory);
    final pending = File('${marker.path}.tmp');
    await pending.writeAsString(value, flush: true);
    await pending.rename(marker.path);
  }

  /// A missing marker is a legacy record. Never treat an unreadable or
  /// invalid marker as permission to replace a title.
  Future<String?> read(String directory) async {
    if (!persistent) return _memory[directory];
    if (directory.isEmpty) return manual;
    try {
      return await _file(directory).readAsString();
    } on PathNotFoundException {
      return null;
    }
  }
}
