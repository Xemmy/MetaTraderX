import 'package:flutter/material.dart';

import 'app_colors.dart';

/// Brightness-resolved semantic colours, read via `context.tokens`
/// (see `theme_context.dart`).
///
/// Only colours live here. Spacing, radius, stroke and motion are plain
/// `const` statics in `app_spacing.dart`, because they do not vary with
/// brightness and because keeping them const matters at ~200 call sites.
///
/// This is a [ThemeExtension] rather than a static class with an `isDark`
/// switch for three reasons specific to this codebase:
///
/// 1. Six widgets currently recompute `theme.brightness == Brightness.dark`
///    and branch by hand (collapsible_section_card, positions_tab,
///    emergency_panel, blocked_action_card, feature_info_icon,
///    recommendation_card). Resolving brightness once, here, retires that
///    duplication instead of spreading it further.
/// 2. [lerp] makes the light/dark switch animate rather than snap -- which
///    matters now that the trader can toggle it by hand, not just follow the
///    system.
/// 3. A widget test can pump a custom [AppTokens] to exercise both
///    brightnesses with no global mutable state, in a suite of 74 files where
///    test-order coupling would be a real hazard.
@immutable
class AppTokens extends ThemeExtension<AppTokens> {
  const AppTokens({
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.brand,
    required this.positive,
    required this.negative,
    required this.brightness,
    this.onBrand = AppColors.black,
    this.brandAlt,
    this.heroGradient,
  });

  /// Scaffold ground.
  final Color background;

  /// Cards and panels.
  final Color surface;

  /// Nested surfaces, pressed states, chart tracks.
  final Color surfaceRaised;

  /// The 1px hairline stroke on every container.
  final Color border;

  final Color textPrimary;

  /// Labels, units, captions -- anything supporting the primary figure.
  final Color textSecondary;

  /// Amber. Brand identity: the FAB, the active nav item, primary CTAs.
  final Color brand;

  /// Emerald/teal. Profit, connected, armed, completed.
  final Color positive;

  /// Coral. Loss, drawdown limits, warnings, and the PANIC affordance.
  final Color negative;

  final Brightness brightness;

  /// Text/icons drawn ON a [brand] fill (the FAB, filled buttons). Explicit
  /// per design rather than derived: computing it from luminance would flip
  /// the classic light theme's amber from white text to black.
  final Color onBrand;

  /// Text/icons drawn ON a [positive] fill (the BUY submit button, a
  /// positive-filled tag). Whichever of black or white contrasts more with
  /// this palette's [positive]: at least 4.7:1 in every shipped palette
  /// (app_design_test.dart asserts 4.5). Hard-coded white measured 1.7-2.5:1
  /// on the dark palettes' greens.
  Color get onPositive => readableOn(positive);

  /// Text/icons drawn ON a [negative] fill (the SELL submit button, the
  /// safety-lockout banner, a Close swipe background). See [onPositive].
  Color get onNegative => readableOn(negative);

  /// Black or white, whichever contrasts more with [fill]. For text on an
  /// accent-coloured fill that is not one of the named tokens (a chart tag
  /// filled with whichever accent its line uses).
  static Color readableOn(Color fill) {
    double contrast(Color a, Color b) {
      final la = a.computeLuminance();
      final lb = b.computeLuminance();
      final hi = la > lb ? la : lb;
      final lo = la > lb ? lb : la;
      return (hi + 0.05) / (lo + 0.05);
    }

    return contrast(AppColors.black, fill) >= contrast(AppColors.white, fill) ? AppColors.black : AppColors.white;
  }

  /// A design's second accent, used with [brand] for gradients. Null (the
  /// classic design) means the design has none -- read [accent2] instead,
  /// which falls back to [brand].
  final Color? brandAlt;

  /// Background of the hero figures (equity, P&L summary). Null keeps them
  /// on a plain [surface] card -- the classic look.
  final LinearGradient? heroGradient;

  Color get accent2 => brandAlt ?? brand;

  bool get isDark => brightness == Brightness.dark;

  /// Maps a P&L figure to its colour. This is the single sink for the 39
  /// scattered `Colors.green.shade600` / `Colors.red.shade600` literals this
  /// app used to spell out per call site.
  ///
  /// Exactly zero resolves to [textSecondary], not to green: a basket sitting
  /// flat is not a winning one, and colouring it as profit overstates it.
  Color pnl(num value) {
    if (value > 0) return positive;
    if (value < 0) return negative;
    return textSecondary;
  }

  /// Low-opacity tint of [accent] for a status-coloured container fill -- the
  /// design's "low-opacity container fills". Pair with [strokeOf] for the
  /// matching border.
  ///
  /// Light mode uses a weaker tint: the same alpha over white reads much
  /// louder than it does over obsidian.
  Color fillOf(Color accent) => accent.withValues(alpha: isDark ? 0.12 : 0.08);

  /// Border stroke matching a [fillOf] fill.
  Color strokeOf(Color accent) => accent.withValues(alpha: isDark ? 0.38 : 0.28);

  /// The glow behind the centre FAB and other elevated brand surfaces.
  List<BoxShadow> glow(Color accent) => [
        BoxShadow(
          color: accent.withValues(alpha: isDark ? 0.45 : 0.28),
          blurRadius: isDark ? 24 : 16,
          spreadRadius: 2,
        ),
      ];

  /// Card elevation. Empty in dark mode by design -- on an obsidian ground a
  /// shadow is invisible and the 1px [border] carries the separation instead.
  List<BoxShadow> get cardShadow => isDark
      ? const []
      : const [
          BoxShadow(
            color: Color(0x140F172A), // #0F172A @ 8%
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
        ];

  static const dark = AppTokens(
    background: AppColors.darkBackground,
    surface: AppColors.darkSurface,
    surfaceRaised: AppColors.darkSurfaceRaised,
    border: AppColors.darkBorder,
    textPrimary: AppColors.darkTextPrimary,
    textSecondary: AppColors.darkTextSecondary,
    brand: AppColors.darkBrand,
    positive: AppColors.darkPositive,
    negative: AppColors.darkNegative,
    brightness: Brightness.dark,
    onBrand: AppColors.black,
  );

  static const light = AppTokens(
    background: AppColors.lightBackground,
    surface: AppColors.lightSurface,
    surfaceRaised: AppColors.lightSurfaceRaised,
    border: AppColors.lightBorder,
    textPrimary: AppColors.lightTextPrimary,
    textSecondary: AppColors.lightTextSecondary,
    brand: AppColors.lightBrand,
    positive: AppColors.lightPositive,
    negative: AppColors.lightNegative,
    brightness: Brightness.light,
    onBrand: AppColors.white,
  );

  @override
  AppTokens copyWith({
    Color? background,
    Color? surface,
    Color? surfaceRaised,
    Color? border,
    Color? textPrimary,
    Color? textSecondary,
    Color? brand,
    Color? positive,
    Color? negative,
    Brightness? brightness,
    Color? onBrand,
    Color? brandAlt,
    LinearGradient? heroGradient,
  }) {
    return AppTokens(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      border: border ?? this.border,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      brand: brand ?? this.brand,
      positive: positive ?? this.positive,
      negative: negative ?? this.negative,
      brightness: brightness ?? this.brightness,
      onBrand: onBrand ?? this.onBrand,
      brandAlt: brandAlt ?? this.brandAlt,
      heroGradient: heroGradient ?? this.heroGradient,
    );
  }

  @override
  AppTokens lerp(ThemeExtension<AppTokens>? other, double t) {
    if (other is! AppTokens) return this;
    return AppTokens(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      border: Color.lerp(border, other.border, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      brand: Color.lerp(brand, other.brand, t)!,
      positive: Color.lerp(positive, other.positive, t)!,
      negative: Color.lerp(negative, other.negative, t)!,
      // Brightness is discrete -- there is no half-dark. Flip at the midpoint
      // so `isDark`-dependent helpers stay self-consistent through the fade.
      brightness: t < 0.5 ? brightness : other.brightness,
      onBrand: Color.lerp(onBrand, other.onBrand, t)!,
      brandAlt: Color.lerp(brandAlt, other.brandAlt, t),
      heroGradient: LinearGradient.lerp(heroGradient, other.heroGradient, t),
    );
  }
}
