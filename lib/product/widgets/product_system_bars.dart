import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Keeps the system icons legible in the safe areas outside each page's AppBar.
class ProductSystemBars extends StatelessWidget {
  const ProductSystemBars({super.key, this.background, required this.child});

  final Color? background;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final surface = background ?? Theme.of(context).colorScheme.surface;
    final brightness = ThemeData.estimateBrightnessForColor(surface);
    final icons = brightness == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarBrightness: brightness,
        statusBarIconBrightness: icons,
        systemNavigationBarColor: surface,
        systemNavigationBarIconBrightness: icons,
      ),
      child: child,
    );
  }
}
