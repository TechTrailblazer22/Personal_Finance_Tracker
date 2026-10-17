import 'package:flutter/material.dart';

/// Brand colour. Everything else (surfaces, text, containers) derives from it for both light and dark.
const Color _seed = Color(0xFF00897B);

/// Meaning-bearing colours that adapt to the theme so they stay readable (>= 4.5:1) on its surfaces.
class FinanceColors {
  FinanceColors._(this.credit, this.debit, this.warning, this.info);

  final Color credit;
  final Color debit;
  final Color warning;
  final Color info;

  static FinanceColors of(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark
        ? FinanceColors._(const Color(0xFF6FD6A0), const Color(0xFFFF8A80), const Color(0xFFFFCA6B), const Color(0xFF8AB4F8))
        : FinanceColors._(const Color(0xFF1B7F4B), const Color(0xFFC62828), const Color(0xFF8A5A00), const Color(0xFF1A56B8));
  }
}

ThemeData buildAppTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(seedColor: _seed, brightness: brightness);
  final base = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: brightness);

  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: color, width: width));

  return base.copyWith(
    scaffoldBackgroundColor: scheme.surface,
    // Never smaller than 12 sp: the old screens used 11 sp labels that were hard to read
    textTheme: base.textTheme.copyWith(
      labelSmall: base.textTheme.labelSmall?.copyWith(fontSize: 12),
      bodySmall: base.textTheme.bodySmall?.copyWith(fontSize: 13),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 1,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
      border: border(scheme.outlineVariant),
      enabledBorder: border(scheme.outlineVariant),
      focusedBorder: border(scheme.primary, 2),
      errorBorder: border(scheme.error),
      focusedErrorBorder: border(scheme.error, 2),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(minimumSize: const Size(48, 48))),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainer,
      indicatorColor: scheme.primaryContainer,
      labelTextStyle: WidgetStatePropertyAll(base.textTheme.labelMedium),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
