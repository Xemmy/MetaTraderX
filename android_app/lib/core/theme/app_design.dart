import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_ornament.dart';
import 'app_shape.dart';
import 'app_tokens.dart';
import 'app_typography.dart';

/// The app's selectable designs (Settings > Appearance > Design). Each is a
/// full dark + light palette plus its own corner radii; Light / Dark /
/// System still picks which of the two a design shows. Chronograph also
/// brings ornaments ([AppOrnament]) and a bundled typeface ([fontFamily]).
///
/// [classic] is the original look and the default, and its tokens are the
/// very same `AppTokens.dark`/`AppTokens.light` constants as always.
enum AppDesign {
  classic('Classic', 'Obsidian and amber. The original MetaTraderX look.'),
  midnight('Midnight', 'Deep navy with electric blue -- calm and glassy.'),
  carbon('Carbon', 'True-black terminal with lime accents and tight corners.'),
  aurora('Aurora', 'Violet and teal with soft, rounded cards.'),
  chronograph('Chronograph', 'Obsidian dial and gilt indices -- a precision instrument.');

  const AppDesign(this.label, this.description);

  final String label;
  final String description;

  /// Stable id for persistence -- never the enum index, which would silently
  /// re-point a saved choice if the list ever changed order.
  String get id => name;

  static AppDesign fromId(String? id) =>
      AppDesign.values.firstWhere((d) => d.name == id, orElse: () => AppDesign.classic);

  AppTokens tokens(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return switch (this) {
      AppDesign.classic => dark ? AppTokens.dark : AppTokens.light,
      AppDesign.midnight => dark ? _midnightDark : _midnightLight,
      AppDesign.carbon => dark ? _carbonDark : _carbonLight,
      AppDesign.aurora => dark ? _auroraDark : _auroraLight,
      AppDesign.chronograph => dark ? _chronographDark : _chronographLight,
    };
  }

  AppShape get shape => switch (this) {
    AppDesign.classic => AppShape.classic,
    AppDesign.midnight => const AppShape(card: 18, chip: 12, hero: 24),
    AppDesign.carbon => const AppShape(card: 6, chip: 4, hero: 8),
    AppDesign.aurora => const AppShape(card: 24, chip: 16, hero: 28),
    AppDesign.chronograph => const AppShape(card: 20, chip: 12, hero: 24),
  };

  /// The design's ornaments ([AppOrnament]). Only Chronograph has any; every
  /// other design gets [AppOrnament.none] and renders as it always did.
  AppOrnament ornament(Brightness brightness) => switch (this) {
    AppDesign.chronograph => brightness == Brightness.dark ? _chronographDarkOrnament : _chronographLightOrnament,
    _ => AppOrnament.none,
  };

  /// The bundled typeface the whole design is set in, or null for the
  /// platform default (Roboto on Android) -- every design but Chronograph.
  String? get fontFamily => this == AppDesign.chronograph ? AppTypography.geist : null;
}

const _midnightDark = AppTokens(
  background: AppColors.midnightDarkBackground,
  surface: AppColors.midnightDarkSurface,
  surfaceRaised: AppColors.midnightDarkSurfaceRaised,
  border: AppColors.midnightDarkBorder,
  textPrimary: AppColors.midnightDarkTextPrimary,
  textSecondary: AppColors.midnightDarkTextSecondary,
  brand: AppColors.midnightDarkBrand,
  positive: AppColors.midnightDarkPositive,
  negative: AppColors.midnightDarkNegative,
  brightness: Brightness.dark,
  onBrand: AppColors.midnightDarkOnBrand,
  brandAlt: AppColors.midnightDarkBrandAlt,
  heroGradient: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [AppColors.midnightDarkHeroStart, AppColors.midnightDarkHeroEnd],
  ),
);

const _midnightLight = AppTokens(
  background: AppColors.midnightLightBackground,
  surface: AppColors.midnightLightSurface,
  surfaceRaised: AppColors.midnightLightSurfaceRaised,
  border: AppColors.midnightLightBorder,
  textPrimary: AppColors.midnightLightTextPrimary,
  textSecondary: AppColors.midnightLightTextSecondary,
  brand: AppColors.midnightLightBrand,
  positive: AppColors.midnightLightPositive,
  negative: AppColors.midnightLightNegative,
  brightness: Brightness.light,
  onBrand: AppColors.midnightLightOnBrand,
  brandAlt: AppColors.midnightLightBrandAlt,
  heroGradient: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [AppColors.midnightLightHeroStart, AppColors.midnightLightHeroEnd],
  ),
);

const _carbonDark = AppTokens(
  background: AppColors.carbonDarkBackground,
  surface: AppColors.carbonDarkSurface,
  surfaceRaised: AppColors.carbonDarkSurfaceRaised,
  border: AppColors.carbonDarkBorder,
  textPrimary: AppColors.carbonDarkTextPrimary,
  textSecondary: AppColors.carbonDarkTextSecondary,
  brand: AppColors.carbonDarkBrand,
  positive: AppColors.carbonDarkPositive,
  negative: AppColors.carbonDarkNegative,
  brightness: Brightness.dark,
  onBrand: AppColors.carbonDarkOnBrand,
  brandAlt: AppColors.carbonDarkBrandAlt,
);

const _carbonLight = AppTokens(
  background: AppColors.carbonLightBackground,
  surface: AppColors.carbonLightSurface,
  surfaceRaised: AppColors.carbonLightSurfaceRaised,
  border: AppColors.carbonLightBorder,
  textPrimary: AppColors.carbonLightTextPrimary,
  textSecondary: AppColors.carbonLightTextSecondary,
  brand: AppColors.carbonLightBrand,
  positive: AppColors.carbonLightPositive,
  negative: AppColors.carbonLightNegative,
  brightness: Brightness.light,
  onBrand: AppColors.carbonLightOnBrand,
  brandAlt: AppColors.carbonLightBrandAlt,
);

const _auroraDark = AppTokens(
  background: AppColors.auroraDarkBackground,
  surface: AppColors.auroraDarkSurface,
  surfaceRaised: AppColors.auroraDarkSurfaceRaised,
  border: AppColors.auroraDarkBorder,
  textPrimary: AppColors.auroraDarkTextPrimary,
  textSecondary: AppColors.auroraDarkTextSecondary,
  brand: AppColors.auroraDarkBrand,
  positive: AppColors.auroraDarkPositive,
  negative: AppColors.auroraDarkNegative,
  brightness: Brightness.dark,
  onBrand: AppColors.auroraDarkOnBrand,
  brandAlt: AppColors.auroraDarkBrandAlt,
  heroGradient: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [AppColors.auroraDarkHeroStart, AppColors.auroraDarkHeroMid, AppColors.auroraDarkHeroEnd],
  ),
);

const _chronographDark = AppTokens(
  background: AppColors.chronographDarkBackground,
  surface: AppColors.chronographDarkSurface,
  surfaceRaised: AppColors.chronographDarkSurfaceRaised,
  border: AppColors.chronographDarkBorder,
  textPrimary: AppColors.chronographDarkTextPrimary,
  textSecondary: AppColors.chronographDarkTextSecondary,
  brand: AppColors.chronographDarkBrand,
  positive: AppColors.chronographDarkPositive,
  negative: AppColors.chronographDarkNegative,
  brightness: Brightness.dark,
  onBrand: AppColors.chronographDarkOnBrand,
  brandAlt: AppColors.chronographDarkBrandAlt,
);

const _chronographLight = AppTokens(
  background: AppColors.chronographLightBackground,
  surface: AppColors.chronographLightSurface,
  surfaceRaised: AppColors.chronographLightSurfaceRaised,
  border: AppColors.chronographLightBorder,
  textPrimary: AppColors.chronographLightTextPrimary,
  textSecondary: AppColors.chronographLightTextSecondary,
  brand: AppColors.chronographLightBrand,
  positive: AppColors.chronographLightPositive,
  negative: AppColors.chronographLightNegative,
  brightness: Brightness.light,
  onBrand: AppColors.chronographLightOnBrand,
  brandAlt: AppColors.chronographLightBrandAlt,
);

/// Engraved section labels: Michroma's wide caps, tracked out the way a
/// watch dial prints its scales.
const _engravedDark = TextStyle(
  fontFamily: AppTypography.michroma,
  fontSize: 9.5,
  fontWeight: FontWeight.w400,
  letterSpacing: 1.7,
  height: 1.35,
  color: AppColors.chronographDarkTextSecondary,
);

const _chronographDarkOrnament = AppOrnament(
  instrumentDials: true,
  crown: true,
  entrance: true,
  splitFigures: true,
  quoteCells: true,
  priceTrack: true,
  pinPad: true,
  engraved: _engravedDark,
  tick: AppColors.chronographDarkTick,
  brandDeep: AppColors.chronographDarkBrandDeep,
);

const _chronographLightOrnament = AppOrnament(
  instrumentDials: true,
  crown: true,
  entrance: true,
  splitFigures: true,
  quoteCells: true,
  priceTrack: true,
  pinPad: true,
  engraved: TextStyle(
    fontFamily: AppTypography.michroma,
    fontSize: 9.5,
    fontWeight: FontWeight.w400,
    letterSpacing: 1.7,
    height: 1.35,
    color: AppColors.chronographLightTextSecondary,
  ),
  tick: AppColors.chronographLightTick,
  brandDeep: AppColors.chronographLightBrandDeep,
);

const _auroraLight = AppTokens(
  background: AppColors.auroraLightBackground,
  surface: AppColors.auroraLightSurface,
  surfaceRaised: AppColors.auroraLightSurfaceRaised,
  border: AppColors.auroraLightBorder,
  textPrimary: AppColors.auroraLightTextPrimary,
  textSecondary: AppColors.auroraLightTextSecondary,
  brand: AppColors.auroraLightBrand,
  positive: AppColors.auroraLightPositive,
  negative: AppColors.auroraLightNegative,
  brightness: Brightness.light,
  onBrand: AppColors.auroraLightOnBrand,
  brandAlt: AppColors.auroraLightBrandAlt,
  heroGradient: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [AppColors.auroraLightHeroStart, AppColors.auroraLightHeroMid, AppColors.auroraLightHeroEnd],
  ),
);
