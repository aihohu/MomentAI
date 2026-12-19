import 'package:flutter/cupertino.dart' show CupertinoThemeData;
import 'package:flutter/material.dart';

abstract final class ProductColors {
  static const paper = Color(0xFFF7F7F8);
  static const surface = Color(0xFFFFFFFF);
  static const ink = Color(0xFF171717);
  static const mutedInk = Color(0xFF666666);
  static const forest = Color(0xFF1F6A4A);
  static const forestSoft = Color(0xFFE8F2EC);
  static const vermilion = Color(0xFFBF2626);
  static const amber = Color(0xFF88500D);
  static const amberSoft = Color(0xFFFFEECF);
  static const line = Color(0xFFE8E8E8);
}

extension ProductThemeContext on BuildContext {
  ColorScheme get productColors => Theme.of(this).colorScheme;
  TextStyle get productSectionTitle => Theme.of(
    this,
  ).textTheme.titleMedium!.copyWith(fontSize: 17, height: 1.35);
  TextStyle get productReadingBody =>
      Theme.of(this).textTheme.bodyLarge!.copyWith(height: 1.65);
}

abstract final class ProductMetrics {
  static const controlRadius = 12.0;
  static const groupRadius = 16.0;
  static const touchTarget = 48.0;
  static const rowHeight = 52.0;
  static const compactGap = 4.0;
  static const inlineGap = 8.0;
  static const itemGap = 12.0;
  static const gutter = 16.0;
  static const groupGap = 24.0;
  static const rowVerticalPadding = 8.0;
  static const iconSmall = 16.0;
  static const icon = 20.0;
  static const iconMedium = 22.0;
  static const badgeRadius = 6.0;
}

ThemeData buildProductTheme({Brightness brightness = Brightness.light}) {
  final dark = brightness == Brightness.dark;
  final colors =
      ColorScheme.fromSeed(
        seedColor: ProductColors.forest,
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xFF86D4A9) : ProductColors.forest,
        onPrimary: dark ? const Color(0xFF0D3424) : Colors.white,
        secondary: dark ? const Color(0xFF86D4A9) : ProductColors.forest,
        onSecondary: dark ? const Color(0xFF0D3424) : Colors.white,
        primaryContainer: dark
            ? const Color(0xFF233E30)
            : ProductColors.forestSoft,
        onPrimaryContainer: dark
            ? const Color(0xFFBAEACC)
            : ProductColors.forest,
        surface: dark ? const Color(0xFF181818) : ProductColors.surface,
        surfaceContainerLowest: dark
            ? const Color(0xFF181818)
            : ProductColors.surface,
        surfaceContainerLow: dark
            ? const Color(0xFF212121)
            : ProductColors.paper,
        surfaceContainer: dark
            ? const Color(0xFF262626)
            : const Color(0xFFF2F2F3),
        surfaceContainerHigh: dark
            ? const Color(0xFF2C2C2C)
            : const Color(0xFFEFEFF0),
        surfaceContainerHighest: dark
            ? const Color(0xFF353535)
            : const Color(0xFFE8E8E9),
        onSurface: dark ? const Color(0xFFF5F5F5) : ProductColors.ink,
        onSurfaceVariant: dark
            ? const Color(0xFFA3A3A3)
            : ProductColors.mutedInk,
        outline: dark ? const Color(0xFF858585) : const Color(0xFF737373),
        outlineVariant: dark ? const Color(0xFF303030) : ProductColors.line,
        tertiary: dark ? const Color(0xFFE9BE78) : ProductColors.amber,
        tertiaryContainer: dark
            ? const Color(0xFF43351E)
            : ProductColors.amberSoft,
        error: dark ? const Color(0xFFFFA995) : ProductColors.vermilion,
        errorContainer: dark
            ? const Color(0xFF502B24)
            : const Color(0xFFFBE5E0),
      );
  const controlShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(
      Radius.circular(ProductMetrics.controlRadius),
    ),
  );
  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(ProductMetrics.controlRadius),
    borderSide: BorderSide(color: colors.outlineVariant),
  );
  const typography = TextTheme(
    headlineMedium: TextStyle(
      fontSize: 28,
      fontWeight: FontWeight.w600,
      height: 1.3,
    ),
    headlineSmall: TextStyle(
      fontSize: 22,
      fontWeight: FontWeight.w600,
      height: 1.35,
    ),
    titleLarge: TextStyle(
      fontSize: 22,
      fontWeight: FontWeight.w600,
      height: 1.35,
    ),
    titleMedium: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w500,
      height: 1.4,
      letterSpacing: 0,
    ),
    titleSmall: TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w500,
      height: 1.4,
      letterSpacing: 0,
    ),
    bodyLarge: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w400,
      height: 1.5,
      letterSpacing: 0,
    ),
    bodyMedium: TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w400,
      height: 1.5,
      letterSpacing: 0,
    ),
    bodySmall: TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w400,
      height: 1.45,
      letterSpacing: 0,
    ),
    labelLarge: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w500,
      height: 1.4,
      letterSpacing: 0,
    ),
    labelMedium: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      height: 1.4,
      letterSpacing: 0,
    ),
    labelSmall: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w400,
      height: 1.4,
      letterSpacing: 0,
    ),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    cupertinoOverrideTheme: CupertinoThemeData(
      primaryColor: colors.primary,
      applyThemeToAll: true,
    ),
    scaffoldBackgroundColor: colors.surface,
    textTheme: typography,
    primaryTextTheme: typography,
    fontFamilyFallback: const ['PingFang SC', 'Heiti SC'],
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        color: colors.onSurface,
        fontSize: 17,
        fontWeight: FontWeight.w600,
      ),
    ),
    cardTheme: CardThemeData(
      color: colors.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(ProductMetrics.groupRadius),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(
          ProductMetrics.touchTarget,
          ProductMetrics.touchTarget,
        ),
        shape: controlShape,
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(
          ProductMetrics.touchTarget,
          ProductMetrics.touchTarget,
        ),
        shape: controlShape,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: colors.surface,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      indicatorColor: Colors.transparent,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 24,
          color: states.contains(WidgetState.selected)
              ? colors.secondary
              : colors.onSurfaceVariant,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 12,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w600
              : FontWeight.w400,
          color: states.contains(WidgetState.selected)
              ? colors.secondary
              : colors.onSurfaceVariant,
        ),
      ),
      height: 60,
    ),
    dividerTheme: DividerThemeData(
      color: colors.outlineVariant,
      thickness: 0.5,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surfaceContainerLow,
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: inputBorder.copyWith(
        borderSide: BorderSide(color: colors.secondary, width: 1.5),
      ),
      hintStyle: TextStyle(color: colors.onSurfaceVariant),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: colors.onSurfaceVariant,
      titleTextStyle: typography.titleMedium!.copyWith(color: colors.onSurface),
      subtitleTextStyle: typography.bodySmall!.copyWith(
        color: colors.onSurfaceVariant,
      ),
    ),
    dialogTheme: DialogThemeData(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(20)),
      ),
      titleTextStyle: typography.titleLarge!.copyWith(color: colors.onSurface),
      contentTextStyle: typography.bodyLarge!.copyWith(color: colors.onSurface),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: colors.outline,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shape: controlShape,
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      elevation: 2,
    ),
  );
}
