import 'package:flutter/material.dart';

import 'ascend_palette.dart';

/// Ascend theme: "Trailhead" light field-guide look.
/// Replaces the earlier dark navy scaffold theme.
ThemeData buildAscendTheme() {
  final ColorScheme scheme =
      ColorScheme.fromSeed(
        seedColor: AscendPalette.summit,
        brightness: Brightness.light,
      ).copyWith(
        primary: AscendPalette.summit,
        onPrimary: AscendPalette.paper,
        secondary: AscendPalette.moss,
        onSecondary: AscendPalette.paper,
        tertiary: AscendPalette.slate,
        onTertiary: AscendPalette.paper,
        surface: AscendPalette.limestone,
        onSurface: AscendPalette.ink,
        error: const Color(0xFFB3261E),
        onError: Colors.white,
      );

  final TextTheme base = ThemeData.light().textTheme.apply(
    bodyColor: AscendPalette.ink,
    displayColor: AscendPalette.ink,
  );
  final TextTheme text = base.copyWith(
    displayLarge: base.displayLarge?.copyWith(
      fontWeight: FontWeight.w900,
      letterSpacing: -2,
      height: 1.0,
    ),
    displayMedium: base.displayMedium?.copyWith(
      fontWeight: FontWeight.w800,
      letterSpacing: -1.2,
      height: 1.02,
    ),
    headlineMedium: base.headlineMedium?.copyWith(
      fontWeight: FontWeight.w800,
      letterSpacing: -0.7,
      height: 1.08,
    ),
    headlineSmall: base.headlineSmall?.copyWith(
      fontWeight: FontWeight.w800,
      letterSpacing: -0.4,
    ),
    titleLarge: base.titleLarge?.copyWith(
      fontWeight: FontWeight.w800,
      letterSpacing: -0.3,
    ),
    titleMedium: base.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    bodyLarge: base.bodyLarge?.copyWith(height: 1.4),
    bodyMedium: base.bodyMedium?.copyWith(height: 1.45),
    bodySmall: base.bodySmall?.copyWith(
      color: AscendPalette.inkSoft,
      height: 1.4,
    ),
    labelLarge: base.labelLarge?.copyWith(
      fontWeight: FontWeight.w800,
      letterSpacing: 0.3,
    ),
    labelSmall: base.labelSmall?.copyWith(
      fontWeight: FontWeight.w800,
      letterSpacing: 1.6,
      color: AscendPalette.moss,
    ),
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AscendPalette.limestone,
    textTheme: text,
    cardColor: AscendPalette.paper,
    dividerColor: AscendPalette.line,
    appBarTheme: AppBarTheme(
      backgroundColor: AscendPalette.limestone,
      foregroundColor: AscendPalette.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: AscendPalette.paper,
      indicatorColor: AscendPalette.summit.withAlpha(38),
      surfaceTintColor: Colors.transparent,
      labelTextStyle: WidgetStatePropertyAll<TextStyle>(
        (text.labelSmall ?? const TextStyle()).copyWith(
          color: AscendPalette.ink,
          letterSpacing: 0.4,
          fontSize: 11,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData>((
        Set<WidgetState> states,
      ) {
        return IconThemeData(
          color: states.contains(WidgetState.selected)
              ? AscendPalette.summit
              : AscendPalette.inkSoft,
        );
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AscendPalette.paper,
      labelStyle: const TextStyle(
        color: AscendPalette.inkSoft,
        fontWeight: FontWeight.w600,
      ),
      hintStyle: TextStyle(color: AscendPalette.inkSoft.withAlpha(150)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: AscendPalette.ink, width: 1.4),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: AscendPalette.summit, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFB3261E), width: 1.4),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFB3261E), width: 2),
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AscendPalette.summit,
      linearTrackColor: AscendPalette.hill,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AscendPalette.ink,
      contentTextStyle: const TextStyle(
        color: AscendPalette.paper,
        fontWeight: FontWeight.w600,
      ),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AscendPalette.ink,
        foregroundColor: AscendPalette.paper,
        minimumSize: const Size(0, 52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w800),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AscendPalette.ink,
        side: const BorderSide(color: AscendPalette.ink, width: 1.4),
        minimumSize: const Size(0, 52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w800),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AscendPalette.ink,
        textStyle: const TextStyle(fontWeight: FontWeight.w800),
      ),
    ),
  );
}
