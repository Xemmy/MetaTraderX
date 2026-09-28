import 'package:flutter/material.dart';

import 'app_shape.dart';
import 'app_tokens.dart';

/// `context.tokens` -- the ergonomic front door to [AppTokens], so call sites
/// read `context.tokens.positive` rather than
/// `Theme.of(context).extension<AppTokens>()!.positive`.
extension AppThemeContext on BuildContext {
  /// The active semantic palette.
  ///
  /// Falls back to [AppTokens.dark] rather than asserting non-null. That is
  /// load-bearing, not defensive noise: ~20 widget tests pump a bare
  /// `MaterialApp(home: Scaffold(body: ...))` with no theme at all (see
  /// alerts_panel_test.dart, safety_lockout_banner_test.dart,
  /// feature_info_icon_test.dart). A `!` here would null-crash every one of
  /// them the moment a token-using widget is pumped in isolation, forcing a
  /// churn of test harnesses that have nothing to do with theming.
  ///
  /// Dark is the fallback because it is this app's primary mode -- it was the
  /// only styled theme before the token layer existed.
  AppTokens get tokens => Theme.of(this).extension<AppTokens>() ?? AppTokens.dark;

  /// The active design's corner radii, falling back to the classic ones for
  /// a bare test harness -- same reasoning as [tokens].
  AppShape get shape => Theme.of(this).extension<AppShape>() ?? AppShape.classic;

  /// Shorthand for the text theme, which token-styled widgets read constantly.
  TextTheme get text => Theme.of(this).textTheme;
}
