import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/product/product_theme.dart';

double _contrast(Color a, Color b) {
  final aLuminance = a.computeLuminance();
  final bLuminance = b.computeLuminance();
  final (lighter, darker) = aLuminance > bLuminance
      ? (aLuminance, bLuminance)
      : (bLuminance, aLuminance);
  return (lighter + .05) / (darker + .05);
}

void main() {
  for (final brightness in Brightness.values) {
    test('action and supporting text stay readable in ${brightness.name}', () {
      final theme = buildProductTheme(brightness: brightness);
      final colors = theme.colorScheme;
      final navigationLabel = theme.navigationBarTheme.labelTextStyle!;
      final selected = navigationLabel.resolve({WidgetState.selected})!.color!;
      final unselected = navigationLabel.resolve({})!.color!;
      for (final (foreground, background) in [
        (colors.onPrimary, colors.primary),
        (colors.onPrimaryContainer, colors.primaryContainer),
        (colors.onSurfaceVariant, colors.surfaceContainerLow),
        (selected, colors.surface),
        (unselected, colors.surface),
        (colors.tertiary, colors.tertiaryContainer),
        (colors.error, colors.errorContainer),
      ]) {
        expect(
          _contrast(foreground, background),
          greaterThanOrEqualTo(4.5),
          reason: 'Text in $foreground on $background',
        );
      }
    });
  }
}
