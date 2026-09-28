import 'package:flutter/material.dart';

import 'app_spacing.dart';

/// A design's corner radii -- the other half of what makes Carbon read as a
/// terminal and Aurora as soft, next to the colours in [AppTokens].
///
/// Its own ThemeExtension rather than more fields on AppTokens, whose
/// contract is "only colours". Read with `context.shape`; falls back to the
/// classic radii (the `AppRadius` constants) when no extension is
/// registered, so a widget pumped bare in a test still renders.
@immutable
class AppShape extends ThemeExtension<AppShape> {
  const AppShape({required this.card, required this.chip, required this.hero});

  /// Cards, panels, blocks.
  final double card;

  /// Chips, inputs, buttons, small tiles.
  final double chip;

  /// Hero figures, sheets, dialogs.
  final double hero;

  BorderRadius get cardRadius => BorderRadius.circular(card);
  BorderRadius get chipRadius => BorderRadius.circular(chip);
  BorderRadius get heroRadius => BorderRadius.circular(hero);

  static const classic = AppShape(card: AppRadius.md, chip: AppRadius.sm, hero: AppRadius.lg);

  @override
  AppShape copyWith({double? card, double? chip, double? hero}) =>
      AppShape(card: card ?? this.card, chip: chip ?? this.chip, hero: hero ?? this.hero);

  @override
  AppShape lerp(ThemeExtension<AppShape>? other, double t) {
    if (other is! AppShape) return this;
    double mix(double a, double b) => a + (b - a) * t;
    return AppShape(card: mix(card, other.card), chip: mix(chip, other.chip), hero: mix(hero, other.hero));
  }
}
