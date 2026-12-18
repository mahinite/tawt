import 'dart:math' as math;
import 'package:flutter/material.dart';

enum LayoutMode { compact, regular, wide, ultraWide }

LayoutMode layoutModeFromSize(Size size) {
  final isLandscape = size.width > size.height;
  final hasSufficientWidthForExpanded = size.width >= 640;

  if (!isLandscape && (size.height < 600 || size.width < 640)) {
    return LayoutMode.compact;
  }
  if (isLandscape && !hasSufficientWidthForExpanded) {
    return LayoutMode.compact;
  }
  if (size.width < 1024) return LayoutMode.regular;
  if (size.width < 1440) return LayoutMode.wide;
  return LayoutMode.ultraWide;
}

/// Fluid sizing helpers mirroring the legacy CSS clamp() rules while staying
/// constraint-safe on arbitrary mobile, tablet, and desktop viewports.
class TawtFluid {
  TawtFluid._();

  static double clampVal(double minVal, double preferred, double maxVal) {
    return math.max(minVal, math.min(preferred, maxVal));
  }

  static double regionTop(Size size) {
    final w = size.width;
    final h = size.height;
    return clampVal(48, math.min(w * 0.08 + 12, h * 0.10), 144);
  }

  /// Landscape-specific top padding that adapts to actual SafeArea height,
  /// reclaiming vertical space on short viewports while matching [regionTop] on larger screens.
  static double regionTopLandscape(Size size) {
    final widthPref = size.width * 0.08 + 12;
    final heightPref = math.min(
      size.height * 0.10,
      math.max(0.0, size.height - 200) * 0.15,
    );
    return clampVal(8, math.min(widthPref, heightPref), 144);
  }

  static double timerFontSize(Size size) {
    final w = size.width;
    final h = size.height;
    return clampVal(76, math.min(w * 0.086 + 52, h * 0.17), 128);
  }

  /// Landscape-specific timer font sizing based on available width and height.
  /// Calculates a ceiling from both dimensions; FittedBox scales down to fit actual allocation.
  static double timerFontSizeLandscape({
    required double availableWidth,
    required double availableHeight,
  }) {
    final widthCeiling = availableWidth * 0.5;
    final heightFactor = availableHeight < 160 ? 0.75 : 0.6;
    final heightCeiling = availableHeight * heightFactor;
    final ceiling = math.max(16.0, math.min(widthCeiling, heightCeiling));

    // Do not let a nominal floor override actual available dimensions.
    final minFont = math.min(72.0, ceiling);
    return clampVal(minFont, ceiling, 300);
  }

  static double pillFontSize(Size size) {
    return clampVal(12.5, math.min(size.width * 0.02, size.height * 0.03), 15);
  }

  static double pillHorizontalPadding(Size size) {
    return clampVal(14, math.min(size.width * 0.035, size.height * 0.04), 18);
  }

  static double pillVerticalPadding(Size size) {
    return clampVal(8, math.min(size.width * 0.015, size.height * 0.022), 11);
  }

  static double statusFontSize(Size size) {
    return clampVal(12, math.min(size.width * 0.015, size.height * 0.025), 14);
  }

  static double controlIconSize(Size size) {
    return clampVal(22, math.min(size.width * 0.04, size.height * 0.05), 26);
  }

  static double controlMainIconSize(Size size) {
    return clampVal(28, math.min(size.width * 0.05, size.height * 0.06), 32);
  }

  static double modalMaxWidth(Size size) {
    return math.min(size.width * 0.92, 420);
  }
}

@immutable
class TawtColors extends ThemeExtension<TawtColors> {
  const TawtColors({
    required this.background,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceSubtle,
    required this.surfaceActive,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.textFaint,
    required this.border,
    required this.borderStrong,
    required this.borderSubtle,
    required this.pillActiveBackground,
    required this.pillActiveText,
    required this.pillInactiveText,
    required this.pillInactiveBorder,
    required this.controlContainerFill,
    required this.controlPrimaryFill,
    required this.progressTrack,
    required this.progressFill,
    required this.destructive,
    required this.scrim,
  });

  final Color background;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceSubtle;
  final Color surfaceActive;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color textFaint;
  final Color border;
  final Color borderStrong;
  final Color borderSubtle;
  final Color pillActiveBackground;
  final Color pillActiveText;
  final Color pillInactiveText;
  final Color pillInactiveBorder;
  final Color controlContainerFill;
  final Color controlPrimaryFill;
  final Color progressTrack;
  final Color progressFill;
  final Color destructive;
  final Color scrim;

  static const dark = TawtColors(
    background: Color(0xFF000000),
    surface: Color(0xFF0A0A0A),
    surfaceElevated: Color(0xFF141414),
    surfaceSubtle: Color(0x0DFFFFFF), // white/5
    surfaceActive: Color(0x1AFFFFFF), // white/10
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xBFFFFFFF), // white/75
    textMuted: Color(0x80FFFFFF), // white/50
    textFaint: Color(0x4DFFFFFF), // white/30
    border: Color(0x1AFFFFFF), // white/10
    borderStrong: Color(0x40FFFFFF), // white/25
    borderSubtle: Color(0x0DFFFFFF), // white/5
    pillActiveBackground: Color(0xFFFFFFFF),
    pillActiveText: Color(0xFF000000),
    pillInactiveText: Color(0xCCFFFFFF), // white/80
    pillInactiveBorder: Color(0x66FFFFFF), // white/40
    controlContainerFill: Color(0x0AFFFFFF), // white/4
    controlPrimaryFill: Color(0x33FFFFFF), // white/20
    progressTrack: Color(0x1AFFFFFF), // white/10
    progressFill: Color(0xFFFFFFFF),
    destructive: Color(0xFFD4D4D8), // monochromatic emphasis for destructive actions
    scrim: Color(0xB3000000),
  );

  static const light = TawtColors(
    background: Color(0xFFFFFFFF),
    surface: Color(0xFFF7F7F7),
    surfaceElevated: Color(0xFFEFEFEF),
    surfaceSubtle: Color(0x0A000000), // black/4
    surfaceActive: Color(0x14000000), // black/8
    textPrimary: Color(0xFF0A0A0A),
    textSecondary: Color(0xBF0A0A0A), // 75%
    textMuted: Color(0x800A0A0A), // 50%
    textFaint: Color(0x4D0A0A0A), // 30%
    border: Color(0x1A000000), // black/10
    borderStrong: Color(0x38000000), // black/22
    borderSubtle: Color(0x0F000000), // black/6
    pillActiveBackground: Color(0xFF0A0A0A),
    pillActiveText: Color(0xFFFFFFFF),
    pillInactiveText: Color(0xCC0A0A0A),
    pillInactiveBorder: Color(0x4D0A0A0A),
    controlContainerFill: Color(0x0A000000),
    controlPrimaryFill: Color(0x24000000),
    progressTrack: Color(0x1A000000),
    progressFill: Color(0xFF0A0A0A),
    destructive: Color(0xFF3F3F46),
    scrim: Color(0x66000000),
  );

  @override
  TawtColors copyWith({
    Color? background,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceSubtle,
    Color? surfaceActive,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? textFaint,
    Color? border,
    Color? borderStrong,
    Color? borderSubtle,
    Color? pillActiveBackground,
    Color? pillActiveText,
    Color? pillInactiveText,
    Color? pillInactiveBorder,
    Color? controlContainerFill,
    Color? controlPrimaryFill,
    Color? progressTrack,
    Color? progressFill,
    Color? destructive,
    Color? scrim,
  }) {
    return TawtColors(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceSubtle: surfaceSubtle ?? this.surfaceSubtle,
      surfaceActive: surfaceActive ?? this.surfaceActive,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      textFaint: textFaint ?? this.textFaint,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      pillActiveBackground: pillActiveBackground ?? this.pillActiveBackground,
      pillActiveText: pillActiveText ?? this.pillActiveText,
      pillInactiveText: pillInactiveText ?? this.pillInactiveText,
      pillInactiveBorder: pillInactiveBorder ?? this.pillInactiveBorder,
      controlContainerFill: controlContainerFill ?? this.controlContainerFill,
      controlPrimaryFill: controlPrimaryFill ?? this.controlPrimaryFill,
      progressTrack: progressTrack ?? this.progressTrack,
      progressFill: progressFill ?? this.progressFill,
      destructive: destructive ?? this.destructive,
      scrim: scrim ?? this.scrim,
    );
  }

  @override
  TawtColors lerp(covariant ThemeExtension<TawtColors>? other, double t) {
    if (other is! TawtColors) return this;
    return TawtColors(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceSubtle: Color.lerp(surfaceSubtle, other.surfaceSubtle, t)!,
      surfaceActive: Color.lerp(surfaceActive, other.surfaceActive, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      textFaint: Color.lerp(textFaint, other.textFaint, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      pillActiveBackground:
          Color.lerp(pillActiveBackground, other.pillActiveBackground, t)!,
      pillActiveText: Color.lerp(pillActiveText, other.pillActiveText, t)!,
      pillInactiveText:
          Color.lerp(pillInactiveText, other.pillInactiveText, t)!,
      pillInactiveBorder:
          Color.lerp(pillInactiveBorder, other.pillInactiveBorder, t)!,
      controlContainerFill:
          Color.lerp(controlContainerFill, other.controlContainerFill, t)!,
      controlPrimaryFill:
          Color.lerp(controlPrimaryFill, other.controlPrimaryFill, t)!,
      progressTrack: Color.lerp(progressTrack, other.progressTrack, t)!,
      progressFill: Color.lerp(progressFill, other.progressFill, t)!,
      destructive: Color.lerp(destructive, other.destructive, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
    );
  }
}

/// Extensibility hook for future shader / ambient visual themes (Brief §7).
/// Remains a no-op layer for the default monochromatic dark and light themes.
@immutable
class TawtAmbientTheme extends ThemeExtension<TawtAmbientTheme> {
  const TawtAmbientTheme({this.shaderAsset, this.intensity = 0});

  final String? shaderAsset;
  final double intensity;

  static const none = TawtAmbientTheme();

  bool get isEnabled => shaderAsset != null && intensity > 0;

  @override
  TawtAmbientTheme copyWith({String? shaderAsset, double? intensity}) {
    return TawtAmbientTheme(
      shaderAsset: shaderAsset ?? this.shaderAsset,
      intensity: intensity ?? this.intensity,
    );
  }

  @override
  TawtAmbientTheme lerp(covariant ThemeExtension<TawtAmbientTheme>? other, double t) {
    if (other is! TawtAmbientTheme) return this;
    return TawtAmbientTheme(
      shaderAsset: t < 0.5 ? shaderAsset : other.shaderAsset,
      intensity: (intensity + (other.intensity - intensity) * t),
    );
  }
}

extension TawtThemeContext on BuildContext {
  TawtColors get tawtColors =>
      Theme.of(this).extension<TawtColors>() ?? TawtColors.dark;

  TawtAmbientTheme get tawtAmbient =>
      Theme.of(this).extension<TawtAmbientTheme>() ?? TawtAmbientTheme.none;
}
