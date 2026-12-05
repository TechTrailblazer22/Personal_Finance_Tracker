import 'package:flutter/material.dart';

import 'tokens.dart';

/// Brand colour: a deep teal. Surfaces, text and containers derive from it for both light and dark, then the
/// surfaces are tuned below so cards lift off the page the same way in either mode.
const Color _seed = Color(0xFF0B7A6E);

/// Meaning-bearing colours that adapt to the theme so they stay readable (>= 4.5:1) on its surfaces.
class FinanceColors {
  FinanceColors._(this.credit, this.debit, this.warning, this.info, this.heroStart, this.heroEnd, this.onHero);

  final Color credit;
  final Color debit;
  final Color warning;
  final Color info;

  /// The two ends of the gradient behind the headline figure on Home, and the text colour on it.
  final Color heroStart;
  final Color heroEnd;
  final Color onHero;

  static FinanceColors of(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark
        ? FinanceColors._(
            const Color(0xFF6FD6A0), const Color(0xFFFF8A80), const Color(0xFFFFCA6B), const Color(0xFF8AB4F8),
            const Color(0xFF0F3F39), const Color(0xFF16584F), const Color(0xFFF2FBF9))
        : FinanceColors._(
            const Color(0xFF1B7F4B), const Color(0xFFC62828), const Color(0xFF8A5A00), const Color(0xFF1A56B8),
            const Color(0xFF064F47), const Color(0xFF0B6E63), const Color(0xFFFFFFFF));
  }
}

ColorScheme _scheme(Brightness brightness) {
  final base = ColorScheme.fromSeed(seedColor: _seed, brightness: brightness);
  // Light: a faint tinted page with white cards. Dark: a near-black page with slightly raised cards.
  return brightness == Brightness.light
      ? base.copyWith(
          surface: const Color(0xFFF3F6F5),
          surfaceContainerLowest: Colors.white,
          surfaceContainerLow: Colors.white,
          surfaceContainer: const Color(0xFFEAF0EE),
          surfaceContainerHigh: const Color(0xFFE3EAE8),
          surfaceContainerHighest: const Color(0xFFDCE4E2),
          outlineVariant: const Color(0xFFD3DCDA),
        )
      : base.copyWith(
          surface: const Color(0xFF0D1312),
          surfaceContainerLowest: const Color(0xFF0A0F0E),
          surfaceContainerLow: const Color(0xFF151D1C),
          surfaceContainer: const Color(0xFF1A2423),
          surfaceContainerHigh: const Color(0xFF212C2B),
          surfaceContainerHighest: const Color(0xFF283332),
          outlineVariant: const Color(0xFF2E3A39),
        );
}

ThemeData buildAppTheme(Brightness brightness) {
  final scheme = _scheme(brightness);
  final base = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: brightness);
  final t = base.textTheme;

  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.md), borderSide: BorderSide(color: color, width: width));

  final fieldBorder = scheme.outline.withValues(alpha: 0.55);

  return base.copyWith(
    scaffoldBackgroundColor: scheme.surface,
    // A clear scale: bold, slightly tightened headings; comfortable body text; never smaller than 12 sp
    textTheme: t.copyWith(
      headlineMedium: t.headlineMedium?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.5),
      headlineSmall: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.3),
      titleLarge: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: t.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      titleSmall: t.titleSmall?.copyWith(fontWeight: FontWeight.w600),
      labelLarge: t.labelLarge?.copyWith(fontWeight: FontWeight.w600),
      bodyMedium: t.bodyMedium?.copyWith(height: 1.4),
      labelSmall: t.labelSmall?.copyWith(fontSize: 12),
      bodySmall: t.bodySmall?.copyWith(fontSize: 13, height: 1.35),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      // Sized explicitly (a title style without a size falls back to 14 sp), on the theme's font
      titleTextStyle: (t.titleLarge ?? const TextStyle()).copyWith(fontSize: 24, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: scheme.onSurface),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.lg),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
    listTileTheme: ListTileThemeData(
      iconColor: scheme.onSurfaceVariant,
      minVerticalPadding: Space.sm,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLow,
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md + 2),
      border: border(fieldBorder),
      enabledBorder: border(fieldBorder),
      focusedBorder: border(scheme.primary, 2),
      errorBorder: border(scheme.error),
      focusedErrorBorder: border(scheme.error, 2),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 52),
        textStyle: t.labelLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 15),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 52),
        textStyle: t.labelLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 15),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.6)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        textStyle: t.labelLarge?.copyWith(fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      elevation: 2,
      highlightElevation: 3,
      extendedTextStyle: t.labelLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 15),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 68,
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      indicatorColor: scheme.primaryContainer,
      indicatorShape: const StadiumBorder(),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return t.labelMedium?.copyWith(
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
        );
      }),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.pill)),
      side: BorderSide(color: scheme.outlineVariant),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        minimumSize: const Size(0, 48),
        textStyle: t.labelLarge?.copyWith(fontWeight: FontWeight.w700),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.6)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      titleTextStyle: t.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: scheme.onSurface),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      showDragHandle: false,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl))),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      linearTrackColor: scheme.surfaceContainerHighest,
      circularTrackColor: Colors.transparent,
    ),
  );
}
