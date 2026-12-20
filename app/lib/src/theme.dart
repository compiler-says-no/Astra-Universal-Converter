import 'package:flutter/material.dart';

/// 颜色随当前系统明暗主题切换。
///
/// 页面里直接引用 `AppColors.*` 即可；主题切换时应用会重建整棵组件树。
class AppColors {
  static Brightness _brightness = Brightness.light;

  static void apply(Brightness brightness) {
    _brightness = brightness;
  }

  static bool get isDark => _brightness == Brightness.dark;

  static Color get background =>
      isDark ? const Color(0xFF0F141E) : const Color(0xFFF3F5FA);
  static Color get surface =>
      isDark ? const Color(0xFF171E2B) : const Color(0xFFFFFFFF);
  static Color get surfaceAlt =>
      isDark ? const Color(0xFF1E2738) : const Color(0xFFF3F5FA);
  static Color get primary => const Color(0xFF2F63F4);
  static Color get primaryDark =>
      isDark ? const Color(0xFF5B8CFF) : const Color(0xFF1E4FD8);
  static Color get textPrimary =>
      isDark ? const Color(0xFFE8ECF5) : const Color(0xFF1B2333);
  static Color get textSecondary =>
      isDark ? const Color(0xFF9AA5BC) : const Color(0xFF677089);
  static Color get border =>
      isDark ? const Color(0xFF2A3446) : const Color(0xFFE5E9F2);
  static Color get success =>
      isDark ? const Color(0xFF4ADE80) : const Color(0xFF12805C);
  static Color get successBg =>
      isDark ? const Color(0xFF123326) : const Color(0xFFEAF7F1);
  static Color get warning =>
      isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);
  static Color get warningBg =>
      isDark ? const Color(0xFF3A2E12) : const Color(0xFFFEF6E7);
  static Color get danger =>
      isDark ? const Color(0xFFF87171) : const Color(0xFFC0392B);
  static Color get dangerBg =>
      isDark ? const Color(0xFF3B1D1D) : const Color(0xFFFDECEA);
  static Color get shadow =>
      isDark ? const Color(0x33000000) : const Color(0x080F1D3A);
}

ThemeData buildAppTheme([Brightness brightness = Brightness.light]) {
  final dark = brightness == Brightness.dark;
  final background = dark ? const Color(0xFF0F141E) : const Color(0xFFF3F5FA);
  final surface = dark ? const Color(0xFF171E2B) : const Color(0xFFFFFFFF);
  final textPrimary = dark ? const Color(0xFFE8ECF5) : const Color(0xFF1B2333);
  final textSecondary = dark ? const Color(0xFF9AA5BC) : const Color(0xFF677089);
  final border = dark ? const Color(0xFF2A3446) : const Color(0xFFE5E9F2);
  const primary = Color(0xFF2F63F4);

  final colorScheme = ColorScheme.fromSeed(
    seedColor: primary,
    brightness: brightness,
  ).copyWith(
    primary: primary,
    surface: surface,
    onSurface: textPrimary,
    onSurfaceVariant: textSecondary,
    outline: border,
  );

  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: background,
    canvasColor: surface,
    cardColor: surface,
    fontFamilyFallback: const [
      'PingFang SC',
      'Microsoft YaHei',
      'Noto Sans CJK SC',
      'sans-serif',
    ],
  );

  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: textPrimary,
      displayColor: textPrimary,
    ),
    dividerColor: border,
    splashFactory: InkSparkle.splashFactory,
    inputDecorationTheme: InputDecorationTheme(
      filled: false,
      labelStyle: TextStyle(color: textSecondary),
      hintStyle: TextStyle(color: textSecondary.withValues(alpha: 0.7)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: primary, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: primary,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: textPrimary,
        side: BorderSide(color: border),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: primary,
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF2A3446) : textPrimary,
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF2A3446) : textPrimary,
        borderRadius: BorderRadius.circular(6),
      ),
    ),
  );
}
