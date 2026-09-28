import 'package:flutter/material.dart';

import 'app_design.dart';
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
  static ThemeData light([AppDesign design = AppDesign.classic]) =>
      _build(design.tokens(Brightness.light), design.shape);

  static ThemeData dark([AppDesign design = AppDesign.classic]) =>
      _build(design.tokens(Brightness.dark), design.shape);

  static ThemeData _build(AppTokens t, AppShape shape) {
    final textTheme = AppTypography.build(t);

    final colorScheme = ColorScheme(
      brightness: t.brightness,
      primary: t.brand,
      onPrimary: t.onBrand,
      secondary: t.positive,
      onSecondary: t.isDark ? Colors.black : Colors.white,
      error: t.negative,
      onError: Colors.white,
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
    );

    final border = BorderSide(color: t.border, width: AppStroke.hairline);

    return ThemeData(
      useMaterial3: true,
      brightness: t.brightness,
      colorScheme: colorScheme,
      textTheme: textTheme,
      scaffoldBackgroundColor: t.background,
      canvasColor: t.background,
      dividerColor: t.border,
      extensions: <ThemeExtension<dynamic>>[t, shape],

      dividerTheme: DividerThemeData(color: t.border, thickness: AppStroke.hairline, space: AppSpacing.xl),

      appBarTheme: AppBarTheme(
        backgroundColor: t.background,
        foregroundColor: t.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: textTheme.titleLarge,
      ),

      cardTheme: CardThemeData(
        color: t.surface,
        surfaceTintColor: Colors.transparent,
        // Dark mode separates surfaces with a border, light mode with a
        // shadow -- a shadow on an obsidian ground is invisible.
        elevation: t.isDark ? 0 : 1,
        shadowColor: t.isDark ? Colors.transparent : null,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: shape.cardRadius, side: border),
      ),

      bottomAppBarTheme: BottomAppBarThemeData(
        color: t.surface,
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
          shape: RoundedRectangleBorder(borderRadius: shape.chipRadius),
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
    );
  }
}
