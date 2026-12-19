import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../domain/timeline/transcription_gap.dart';
import '../../l10n/app_localization.dart';

enum PostLanguage {
  auto,
  zh,
  en,
  ja,
  ko,
  yue;

  String get label => switch (this) {
    auto => l10n.speechLanguageAuto,
    zh => l10n.mandarin,
    en => l10n.languageEnglish,
    ja => l10n.speechLanguageJa,
    ko => l10n.speechLanguageKo,
    yue => l10n.speechLanguageYue,
  };
}

class PostLanguagePreference extends ChangeNotifier {
  PostLanguagePreference({this.directory = getApplicationSupportDirectory});
  final Future<Directory> Function() directory;
  Future<File> _file() async =>
      File('${(await directory()).path}/MomentAI/preferences/post-language');
  PostLanguage value = PostLanguage.auto;
  Future<void>? _loading;
  Future<void> initialize() => _loading ??= _load();
  Future<void> _load() async {
    try {
      value = await read();
    } on MissingPluginException {
      return;
    } on FileSystemException {
      return;
    }
    notifyListeners();
  }

  Future<PostLanguage> read() async {
    final file = await _file();
    if (!await file.exists()) return PostLanguage.auto;
    return PostLanguage.values.asNameMap()[await file.readAsString()] ??
        PostLanguage.auto;
  }

  Future<void> write(PostLanguage language) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.part');
    await temporary.writeAsString(language.name, flush: true);
    await temporary.rename(file.path);
    value = language;
    notifyListeners();
  }
}

class PostTranscriptionCancelled implements Exception {
  const PostTranscriptionCancelled();
  @override
  String toString() => l10n.postTranscriptionCancelled;
}

class PostTranscriptionRun extends ChangeNotifier {
  PostTranscriptionRun(this.language) : gap = null;
  PostTranscriptionRun.forGap(this.language, int startSample, int endSample)
    : gap = (start: startSample, end: endSample);
  final GapRange? gap;
  int? get gapStartSample => gap?.start;
  int? get gapEndSample => gap?.end;
  final PostLanguage language;
  double progress = 0;
  bool cancelled = false;
  bool _committing = false;
  bool get committing => _committing;
  void beginCommit() {
    checkCancelled();
    _committing = true;
    progress = 1;
    notifyListeners();
  }

  SendPort? _worker;
  void cancel() {
    if (committing || cancelled) return;
    cancelled = true;
    _worker?.send(true);
    notifyListeners();
  }

  void checkCancelled() {
    if (cancelled) throw const PostTranscriptionCancelled();
  }

  void onMessage(dynamic value) {
    if (value is SendPort) {
      _worker = value;
      if (cancelled) value.send(true);
    } else if (value is double) {
      progress = value;
      notifyListeners();
    }
  }
}
