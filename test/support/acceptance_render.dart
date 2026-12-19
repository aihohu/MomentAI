import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const acceptanceRenderBoundary = Key('acceptance-render');

Future<void> loadAcceptanceFonts() async {
  await _font(
    'Acceptance Chinese',
    File(
      Platform.environment['MOMENT_AI_CHINESE_FONT'] ??
          '/System/Library/Fonts/Hiragino Sans GB.ttc',
    ),
  );
  final sdk = Platform.environment['FLUTTER_ROOT']!;
  await _font(
    'MaterialIcons',
    File('$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
  );
}

ThemeData acceptanceTheme(ThemeData theme) => theme.copyWith(
  listTileTheme: theme.listTileTheme.copyWith(
    titleTextStyle: theme.listTileTheme.titleTextStyle?.copyWith(
      fontFamily: 'Acceptance Chinese',
    ),
    subtitleTextStyle: theme.listTileTheme.subtitleTextStyle?.copyWith(
      fontFamily: 'Acceptance Chinese',
    ),
  ),
  dialogTheme: theme.dialogTheme.copyWith(
    titleTextStyle: theme.dialogTheme.titleTextStyle?.copyWith(
      fontFamily: 'Acceptance Chinese',
    ),
    contentTextStyle: theme.dialogTheme.contentTextStyle?.copyWith(
      fontFamily: 'Acceptance Chinese',
    ),
  ),
  appBarTheme: theme.appBarTheme.copyWith(
    titleTextStyle: theme.appBarTheme.titleTextStyle?.copyWith(
      fontFamily: 'Acceptance Chinese',
    ),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: theme.filledButtonTheme.style!.copyWith(
      textStyle: WidgetStatePropertyAll(
        theme.filledButtonTheme.style!.textStyle!
            .resolve({})!
            .copyWith(fontFamily: 'Acceptance Chinese'),
      ),
    ),
  ),
  textTheme: theme.textTheme.apply(fontFamily: 'Acceptance Chinese'),
  primaryTextTheme: theme.primaryTextTheme.apply(
    fontFamily: 'Acceptance Chinese',
  ),
);

Future<void> _font(String family, File file) async {
  final data = await file.readAsBytes();
  await (FontLoader(
    family,
  )..addFont(Future.value(ByteData.sublistView(data)))).load();
}

Future<void> saveAcceptanceFrame(
  WidgetTester t,
  String directory,
  int width,
  String name,
) async {
  final oldShadows = debugDisableShadows;
  debugDisableShadows = false;
  try {
    final board = t.renderObject<RenderRepaintBoundary>(
      find.byKey(acceptanceRenderBoundary),
    );
    void repaint(RenderObject node) {
      node.markNeedsPaint();
      node.visitChildren(repaint);
    }

    repaint(board);
    await t.pump();
  } finally {
    debugDisableShadows = oldShadows;
  }
  final bounds = <String, Object?>{};
  for (final w in t.allWidgets) {
    final k = w.key;
    if (k is! ValueKey<String>) continue;
    final f = find.byKey(k);
    if (f.evaluate().length != 1 || f.hitTestable().evaluate().isEmpty) {
      continue;
    }
    final rect = t.getRect(f);
    bounds[k.value] = [rect.left, rect.top, rect.width, rect.height];
  }
  await t.runAsync(() async {
    final dir = Directory(directory);
    await dir.create(recursive: true);
    final board = t.renderObject<RenderRepaintBoundary>(
      find.byKey(acceptanceRenderBoundary),
    );
    final image = await board.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    await File(
      '${dir.path}/$width-$name.png',
    ).writeAsBytes(data!.buffer.asUint8List());
    await File(
      '${dir.path}/$width-$name.json',
    ).writeAsString(jsonEncode(bounds));
  });
}
