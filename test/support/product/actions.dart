import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/l10n/app_localization.dart';

Future<void> startProductCapture(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('product-primary-action')));
  await tester.pumpAndSettle();
}

Future<void> tapDetailMenuAction(WidgetTester tester, Key actionKey) async {
  await tester.tap(find.byKey(const Key('product-session-actions')));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(actionKey));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(actionKey));
  await tester.pumpAndSettle();
}

Future<void> openSettingsItem(WidgetTester tester, String key) async {
  await tester.tap(find.text(l10n.settings).last);
  await tester.pumpAndSettle();
  final row = find.byKey(ValueKey(key));
  final list = find
      .descendant(
        of: find.byKey(const PageStorageKey('product-settings')),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(row.hitTestable(), 160, scrollable: list);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
}

Future<void> tapPrivacyAction(WidgetTester tester, String key) async {
  final action = find.byKey(ValueKey(key));
  final list = find
      .descendant(
        of: find.byKey(const Key('privacy-permissions-list')),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(action.hitTestable(), 100, scrollable: list);
  await tester.tap(action);
  await tester.pumpAndSettle();
}
