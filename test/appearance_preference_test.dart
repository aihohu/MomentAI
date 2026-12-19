import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/product/appearance_preference.dart';

void main() {
  test(
    'an unavailable appearance store leaves the app usable and allows retry',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'momentai-appearance-write-',
      );
      addTearDown(() => root.delete(recursive: true));
      bool unavailable = true;
      final preference = AppearancePreference(
        directory: () async {
          if (unavailable) throw const FileSystemException('unavailable');
          return root;
        },
      );
      await preference.initialize();
      await expectLater(
        preference.select(ThemeMode.dark),
        throwsA(isA<FileSystemException>()),
      );
      expect(preference.mode, ThemeMode.system);
      unavailable = false;
      await preference.select(ThemeMode.dark);
      expect(preference.mode, ThemeMode.dark);
    },
  );

  test(
    'appearance survives restart and recovers from an unknown preference',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'momentai-appearance-',
      );
      addTearDown(() => root.delete(recursive: true));
      AppearancePreference fresh() =>
          AppearancePreference(directory: () async => root);
      final preference = fresh();
      await preference.initialize();
      expect(preference.mode, ThemeMode.system);

      await Future.wait([
        preference.select(ThemeMode.light),
        preference.select(ThemeMode.dark),
      ]);
      final restarted = fresh();
      await restarted.initialize();
      expect(restarted.mode, ThemeMode.dark);

      await File(
        '${root.path}/MomentAI/preferences/appearance',
      ).writeAsString('unknown');
      final fallback = fresh();
      await fallback.initialize();
      expect(fallback.mode, ThemeMode.system);
      await fallback.select(ThemeMode.light);
      final repaired = fresh();
      await repaired.initialize();
      expect(repaired.mode, ThemeMode.light);
    },
  );
}
