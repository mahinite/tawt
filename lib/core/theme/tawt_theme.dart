import 'package:flutter/material.dart';
import 'tokens.dart';

class TawtTheme {
  TawtTheme._();

  static const String darkId = 'dark';
  static const String lightId = 'light';

  static ThemeData fromId(String themeId) {
    return switch (themeId) {
      lightId => light(),
      _ => dark(),
    };
  }

  static ThemeMode themeModeFromId(String themeId) {
    return switch (themeId) {
      lightId => ThemeMode.light,
      _ => ThemeMode.dark,
    };
  }

  static ThemeData dark() => _build(
        brightness: Brightness.dark,
        colors: TawtColors.dark,
      );

  static ThemeData light() => _build(
        brightness: Brightness.light,
        colors: TawtColors.light,
      );

  static ThemeData _build({
    required Brightness brightness,
    required TawtColors colors,
  }) {
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: 'Geist',
      scaffoldBackgroundColor: colors.background,
      canvasColor: colors.surface,
      colorScheme: ColorScheme(
        brightness: brightness,
        primary: colors.pillActiveBackground,
        onPrimary: colors.pillActiveText,
        secondary: colors.textSecondary,
        onSecondary: colors.background,
        error: colors.destructive,
        onError: colors.background,
        surface: colors.surface,
        onSurface: colors.textPrimary,
        outline: colors.border,
      ),
      splashFactory: NoSplash.splashFactory,
      highlightColor: colors.surfaceActive,
      hoverColor: colors.surfaceSubtle,
      focusColor: colors.surfaceActive,
      dividerColor: colors.borderSubtle,
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colors.textPrimary,
        selectionColor: colors.surfaceActive,
        selectionHandleColor: colors.textPrimary,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceSubtle,
        hintStyle: TextStyle(color: colors.textFaint),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: colors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: colors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: colors.borderStrong),
        ),
      ),
      iconTheme: IconThemeData(
        color: colors.textPrimary,
      ),
      textTheme: TextTheme(
        bodyLarge: TextStyle(color: colors.textPrimary, fontFamily: 'Geist'),
        bodyMedium: TextStyle(color: colors.textPrimary, fontFamily: 'Geist'),
        bodySmall: TextStyle(color: colors.textMuted, fontFamily: 'Geist'),
        titleLarge: TextStyle(
          color: colors.textPrimary,
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
        ),
        titleMedium: TextStyle(
          color: colors.textPrimary,
          fontFamily: 'Geist',
          fontWeight: FontWeight.w500,
        ),
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: colors.background,
        foregroundColor: colors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.border),
        ),
        textStyle: TextStyle(
          fontFamily: 'Geist',
          color: colors.textPrimary,
        ),
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(
            fontFamily: 'Geist',
            color: colors.textPrimary,
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: colors.borderStrong),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          side: BorderSide(color: colors.borderStrong),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colors.pillActiveBackground,
        contentTextStyle: TextStyle(
          fontFamily: 'Geist',
          color: colors.pillActiveText,
        ),
        actionTextColor: colors.pillActiveText,
        behavior: SnackBarBehavior.floating,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      extensions: [
        colors,
        TawtAmbientTheme.none,
      ],
    );
  }
}
