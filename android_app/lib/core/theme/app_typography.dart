import 'package:flutter/material.dart';

import 'app_tokens.dart';

/// The type scale. Sizes and weights are shared across both themes; only the
/// colours differ, which is why this takes an [AppTokens] rather than a
/// [Brightness].
abstract final class AppTypography {
  /// Tabular figures for anything that ticks.
  ///
  /// Proportional digits change width as they change value, so a live P&L or
  /// price re-flows on every update and the decimal point wanders. This is the
  /// style every money/price/percent figure in the app should use. The pattern
  /// already existed in feature_info_icon.dart; this promotes it to a rule.
  static const numericFeatures = [FontFeature.tabularFigures()];

  /// Bundled families (pubspec.yaml `fonts:`), used by the Chronograph design
  /// only. Geist carries real tabular figures, so [numericFeatures] still
  /// holds ticking money steady.
  static const geist = 'Geist';
  static const michroma = 'Michroma';

  /// [lightFigures] sets hero figures large and light (Chronograph) instead
  /// of the classic 28/600.
  static TextTheme build(AppTokens tokens, {bool lightFigures = false}) {
    final primary = tokens.textPrimary;
    final secondary = tokens.textSecondary;

    return TextTheme(
      // Hero figures: account equity, the number in the middle of a ring.
      displaySmall: TextStyle(
        fontSize: lightFigures ? 36 : 28,
        fontWeight: lightFigures ? FontWeight.w300 : FontWeight.w600,
        color: primary,
        letterSpacing: lightFigures ? -1.2 : -0.5,
        fontFeatures: numericFeatures,
      ),
      headlineSmall: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: primary),

      // Section and card titles.
      titleLarge: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: primary),
      titleMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: primary),
      titleSmall: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: primary),

      bodyLarge: TextStyle(fontSize: 16, color: primary),
      bodyMedium: TextStyle(fontSize: 14, color: primary),
      bodySmall: TextStyle(fontSize: 12, color: secondary),

      labelLarge: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: primary),
      labelMedium: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: secondary),
      labelSmall: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: secondary),
    );
  }
}
