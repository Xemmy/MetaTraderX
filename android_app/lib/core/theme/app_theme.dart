import 'package:flutter/material.dart';

import 'app_design.dart';
import 'app_experimental.dart';
import 'app_shape.dart';
import 'app_spacing.dart';
import 'app_tokens.dart';
import 'app_typography.dart';

/// Builds the [ThemeData] for each brightness from [AppTokens].
///
/// Two jobs here, and the second is the one that matters for migration:
///
/// 1. Register [AppTokens] as a theme extension, so `context.tokens` works.
/// 2. Map the token palette onto Material's own [ColorScheme] slots, so the
///    ~90 widgets that already read `colorScheme.outline` /
///    `colorScheme.error` / `colorScheme.surfaceContainerHighest` pick up the
///    new design language **without being touched**. That mapping is what lets
///    the token layer land as an additive change rather than a 124-file
///    rewrite.
abstract final class AppTheme {
  /// [design] defaults to the classic look, whose tokens are exactly
  /// `AppTokens.light`/`AppTokens.dark` -- so a bare `AppTheme.light()` is
  /// what it always was.
  ///
  /// [experimental] layers the experimental design's component styling on top
  /// of the chosen design: larger radii, flat bordered cards, a tinted
  /// app/nav bar, pill buttons and segmented controls. Colours still come
  /// from the design's tokens.
  static ThemeData light([AppDesign design = AppDesign.classic, bool experimental = false]) =>
      _build(design, Brightness.light, experimental);

  static ThemeData dark([AppDesign design = AppDesign.classic, bool experimental = false]) =>
      _build(design, Brightness.dark, experimental);

  static ThemeData _build(AppDesign design, Brightness brightness, bool experimental) {
    final t = design.tokens(brightness);
    final baseShape = design.shape;
    final ornament = design.ornament(brightness);
    // Experimental: every container steps up one radius so cards read as the
    // mockup's soft panels. Widgets read `context.shape`, so this reaches
    // them without being touched.
    final shape = experimental
        ? AppShape(card: baseShape.card + 4, chip: baseShape.chip + 4, hero: baseShape.hero + 4)
        : baseShape;
    // A design with its own typeface sets it on these styles directly, not
    // only via ThemeData.fontFamily: the app bar, dialogs, snack bars, chips
    // and buttons below are handed these styles, and without the family
    // they would quietly fall back to the platform font.
    var textTheme = AppTypography.build(t, lightFigures: ornament.splitFigures);
    final fontFamily = design.fontFamily;
    if (fontFamily != null) textTheme = textTheme.apply(fontFamily: fontFamily);

    final colorScheme = ColorScheme(
      brightness: t.brightness,
      primary: t.brand,
      onPrimary: t.onBrand,
      secondary: t.positive,
      onSecondary: t.onPositive,
      error: t.negative,
      // Was Colors.white: 2.6-3.8:1 on the dark palettes' negatives (the
      // safety-lockout banner text). onNegative is >= 4.5 everywhere.
      onError: t.onNegative,
      surface: t.surface,
      onSurface: t.textPrimary,

      // The migration-critical slots. Existing call sites use `outline` for
      // muted label text (metric_tile.dart, positions_tab.dart) and
      // `outlineVariant` for container borders (command_bar_screen.dart's
      // Advanced panel, its sticky footer) -- so those two must land on
      // textSecondary and border respectively, not on Material defaults.
      outline: t.textSecondary,
      outlineVariant: t.border,

      surfaceContainerHighest: t.surfaceRaised,
      surfaceContainerHigh: t.surfaceRaised,
      surfaceContainer: t.surface,
      surfaceContainerLow: t.surface,
      surfaceContainerLowest: t.background,

      errorContainer: t.fillOf(t.negative),
      onErrorContainer: t.negative,
      primaryContainer: t.fillOf(t.brand),
      onPrimaryContainer: t.brand,
      secondaryContainer: t.fillOf(t.positive),
      onSecondaryContainer: t.positive,

      // Slots that call sites read but this scheme used to leave unset, so
      // they fell back to Material defaults: onSurfaceVariant resolved to
      // onSurface (secondary text drawn as primary), tertiary* to the profit
      // colour, inverse* to Material's own.
      onSurfaceVariant: t.textSecondary,
      tertiary: t.accent2,
      onTertiary: t.onBrand,
      tertiaryContainer: t.fillOf(t.brand),
      onTertiaryContainer: t.textPrimary,
      inverseSurface: t.textPrimary,
      onInverseSurface: t.background,
    );

    final border = BorderSide(color: t.border, width: AppStroke.hairline);

    return ThemeData(
      useMaterial3: true,
      brightness: t.brightness,
      colorScheme: colorScheme,
      fontFamily: fontFamily,
      textTheme: textTheme,
      scaffoldBackgroundColor: t.background,
      canvasColor: t.background,
      dividerColor: t.border,
      extensions: <ThemeExtension<dynamic>>[t, shape, AppExperimental(enabled: experimental), ornament],

      dividerTheme: DividerThemeData(color: t.border, thickness: AppStroke.hairline, space: AppSpacing.xl),

      appBarTheme: AppBarTheme(
        backgroundColor: t.background,
        foregroundColor: t.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: experimental ? textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700) : textTheme.titleLarge,
        centerTitle: experimental ? false : null,
      ),

      cardTheme: CardThemeData(
        color: t.surface,
        surfaceTintColor: Colors.transparent,
        // Dark mode separates surfaces with a border, light mode with a
        // shadow -- a shadow on an obsidian ground is invisible.
        elevation: experimental || t.isDark ? 0 : 1,
        shadowColor: experimental || t.isDark ? Colors.transparent : null,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: shape.cardRadius, side: border),
      ),

      bottomAppBarTheme: BottomAppBarThemeData(
        color: experimental ? t.surfaceRaised : t.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 64,
      ),

      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: t.brand,
        foregroundColor: t.onBrand,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 0,
        shape: const CircleBorder(),
      ),

      chipTheme: ChipThemeData(
        backgroundColor: t.surfaceRaised,
        selectedColor: t.fillOf(t.brand),
        side: border,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.pillShape),
        labelStyle: textTheme.labelLarge,
        secondaryLabelStyle: textTheme.labelLarge?.copyWith(color: t.brand),
      ),

      listTileTheme: ListTileThemeData(
        textColor: t.textPrimary,
        iconColor: t.textSecondary,
        shape: RoundedRectangleBorder(borderRadius: shape.chipRadius),
      ),

      snackBarTheme: SnackBarThemeData(
        backgroundColor: t.surfaceRaised,
        contentTextStyle: textTheme.bodyMedium,
        actionTextColor: t.brand,
        // Material 3's default is the inverse-surface colour, which all but
        // vanishes on this raised surface in the light theme.
        closeIconColor: t.textSecondary,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: shape.chipRadius),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: t.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: textTheme.titleLarge,
        contentTextStyle: textTheme.bodyMedium,
        shape: RoundedRectangleBorder(borderRadius: shape.heroRadius, side: border),
      ),

      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: t.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(shape.hero)),
        ),
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.isDark ? t.background : t.surfaceRaised,
        labelStyle: TextStyle(color: t.textSecondary),
        hintStyle: TextStyle(color: t.textSecondary),
        border: OutlineInputBorder(borderRadius: shape.chipRadius, borderSide: border),
        enabledBorder: OutlineInputBorder(borderRadius: shape.chipRadius, borderSide: border),
        focusedBorder: OutlineInputBorder(
          borderRadius: shape.chipRadius,
          borderSide: BorderSide(color: t.brand, width: AppStroke.emphasis),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: shape.chipRadius,
          borderSide: BorderSide(color: t.negative, width: AppStroke.hairline),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: shape.chipRadius,
          borderSide: BorderSide(color: t.negative, width: AppStroke.emphasis),
        ),
      ),

      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: experimental ? const StadiumBorder() : RoundedRectangleBorder(borderRadius: shape.chipRadius),
          textStyle: textTheme.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: border,
          shape: RoundedRectangleBorder(borderRadius: shape.chipRadius),
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(textStyle: textTheme.labelLarge),
      ),

      // The experimental design's remaining controls. Left at Material's
      // defaults otherwise, so the classic look is byte-for-byte unchanged.
      segmentedButtonTheme: experimental
          ? SegmentedButtonThemeData(
              style: ButtonStyle(
                shape: WidgetStatePropertyAll(const StadiumBorder()),
                side: WidgetStatePropertyAll(border),
                backgroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.selected) ? t.fillOf(t.brand) : t.surfaceRaised,
                ),
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.selected) ? t.brand : t.textSecondary,
                ),
              ),
            )
          : null,
      switchTheme: experimental
          ? SwitchThemeData(
              thumbColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.selected) ? t.onBrand : t.textSecondary,
              ),
              trackColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.selected) ? t.brand : t.surfaceRaised,
              ),
              trackOutlineColor: WidgetStatePropertyAll(t.border),
            )
          : null,
      progressIndicatorTheme: experimental
          ? ProgressIndicatorThemeData(color: t.brand, linearTrackColor: t.surfaceRaised)
          : null,
    );
  }
}
