import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/product/post_recording_ai_preference.dart';

void main() {
  test(
    'post-recording consent is opt-in, survives restart and can be revoked',
    () async {
      final root = await Directory.systemTemp.createTemp('moment-post-ai-');
      addTearDown(() => root.delete(recursive: true));
      PostRecordingAiPreference fresh() =>
          PostRecordingAiPreference(directory: () async => root);
      final preference = fresh();
      await preference.initialize();
      expect(preference.automatic, isFalse);
      await preference.setAutomatic(true);
      final restarted = fresh();
      await restarted.initialize();
      expect(restarted.automatic, isTrue);
      await restarted.setAutomatic(false);
      final revoked = fresh();
      await revoked.initialize();
      expect(revoked.automatic, isFalse);
      await File(
        '${root.path}/MomentAI/preferences/post-recording-ai',
      ).writeAsString('unrecognized');
      final unknown = fresh();
      await unknown.initialize();
      expect(unknown.automatic, isFalse);
    },
  );
}
