import 'package:flutter/material.dart';

/// The spacing scale. Every gap and padding in the app is one of these, so rhythm is the same on every screen.
abstract final class Space {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;

  /// Horizontal screen margin.
  static const double page = 16;
}

/// Corner radii: small controls, inputs and buttons, cards, and fully round.
abstract final class Radii {
  static const double sm = 10;
  static const double md = 14;
  static const double lg = 20;
  static const double xl = 28;
  static const double pill = 999;
}

/// Digits of equal width, so a column of amounts lines up and a changing figure does not jiggle.
TextStyle tabular([TextStyle? base]) => (base ?? const TextStyle()).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

/// A vertical gap, `Gap(Space.md)`.
class Gap extends StatelessWidget {
  const Gap(this.size, {super.key});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(height: size, width: size);
}
