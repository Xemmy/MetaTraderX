import 'package:flutter/material.dart';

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
  static ThemeData light() => _build(AppTokens.light);

  static ThemeData dark() => _build(AppTokens.dark);

  static ThemeData _build(AppTokens t) {
    final textTheme = AppTypography.build(t);

    final colorScheme = ColorScheme(
      brightness: t.brightness,
      primary: t.brand,
      onPrimary: t.isDark ? Colors.black : Colors.white,
      secondary: t.positive,
      onSecondary: t.isDark ? Colors.black : Colors.white,
      error: t.negative,
      onError: Colors.white,
      surface: t.surface,
      onSurface: t.textPrimary,

      // The migration-critical slots. Existing call sites use `outline` for
      // muted label text (live_metrics_panel.dart, dashboard_tab.dart) and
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
      extensions: <ThemeExtension<dynamic>>[t],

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
        shape: RoundedRectangleBorder(borderRadius: AppRadius.cardShape, side: border),
      ),

      bottomAppBarTheme: BottomAppBarThemeData(
        color: t.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 64,
      ),

      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: t.brand,
        foregroundColor: t.isDark ? Colors.black : Colors.white,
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
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.chipShape),
      ),

      snackBarTheme: SnackBarThemeData(
        backgroundColor: t.surfaceRaised,
        contentTextStyle: textTheme.bodyMedium,
        actionTextColor: t.brand,
        behavior: SnackBarBehavior.floating,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.chipShape),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: t.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: textTheme.titleLarge,
        contentTextStyle: textTheme.bodyMedium,
        shape: RoundedRectangleBorder(borderRadius: AppRadius.heroShape, side: border),
      ),

      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: t.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
        ),
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.isDark ? t.background : t.surfaceRaised,
        labelStyle: TextStyle(color: t.textSecondary),
        hintStyle: TextStyle(color: t.textSecondary),
        border: OutlineInputBorder(borderRadius: AppRadius.chipShape, borderSide: border),
        enabledBorder: OutlineInputBorder(borderRadius: AppRadius.chipShape, borderSide: border),
        focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.chipShape,
          borderSide: BorderSide(color: t.brand, width: AppStroke.emphasis),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: AppRadius.chipShape,
          borderSide: BorderSide(color: t.negative, width: AppStroke.hairline),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: AppRadius.chipShape,
          borderSide: BorderSide(color: t.negative, width: AppStroke.emphasis),
        ),
      ),

      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.chipShape),
          textStyle: textTheme.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: border,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.chipShape),
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(textStyle: textTheme.labelLarge),
      ),
    );
  }
}
