import 'dart:io';

import 'package:flutter/foundation.dart';

const internalDiagnostics = bool.fromEnvironment(
  'MOMENTAI_SUMMARY_DIAGNOSTICS',
);

// Flutter's iOS logger writes to syslog. A devicectl console launched with
// the application reads stdout. Listen for an async disconnect only once.
final _console = stdout.nonBlocking..done.ignore();

/// For opt-in timing and sample counters only. Never pass an external payload.
void writeInternalDiagnostic(String line) {
  if (!internalDiagnostics) return;
  try {
    if (Platform.isIOS) {
      _console.writeln(line);
    } else {
      debugPrint(line);
    }
  } catch (_) {
    // A closed console cannot interrupt capture, streaming or persistence.
  }
}
