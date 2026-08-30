import 'package:flutter/painting.dart';

/// The raw palette. **The only place in `lib/` where a colour hex literal is
/// allowed** (see `test/no_raw_colors_test.dart`, which enforces that).
///
/// Nothing here is semantic -- these are just the paints. What each one
/// *means* (surface, profit, danger) is decided once in [AppTokens], which is
/// what widgets actually read. That split is deliberate: a widget asking for
/// "the profit colour" should not have to know that profit is emerald in dark
/// mode and a deeper teal in light mode.
///
/// Mirrored verbatim by `docs/design/metatraderx_dashboard_reference.jsx`, the
/// React design spec. `test/design_token_parity_test.dart` fails if the two
/// drift apart.
abstract final class AppColors {
  // ---------------------------------------------------------------- dark ---

  /// Deep obsidian. The app's ground -- darker than any surface sat on it.
  static const darkBackground = Color(0xFF0A0B10);

  /// Dark charcoal. Cards and panels.
  static const darkSurface = Color(0xFF141620);

  /// One step lighter. Nested surfaces, hover/pressed, chart tracks.
  static const darkSurfaceRaised = Color(0xFF1C1F2E);

  /// 1px hairline. In dark mode the border does the work elevation does in
  /// light mode -- there are no shadows on an obsidian ground.
  static const darkBorder = Color(0xFF2A2E42);

  static const darkTextPrimary = Color(0xFFFFFFFF);

  /// Slate gray. Labels, units, anything supporting.
  static const darkTextSecondary = Color(0xFF8E95A5);

  /// Warm amber. Brand, the FAB, the active nav item, primary CTAs.
  static const darkBrand = Color(0xFFF59E0B);

  /// Emerald. Profit, connected, completed.
  static const darkPositive = Color(0xFF10B981);

  /// Soft coral. Loss, limits, warnings, PANIC.
  static const darkNegative = Color(0xFFF43F5E);

  // --------------------------------------------------------------- light ---

  /// Soft neutral gray, not white: pure-white cards need something to sit on.
  static const lightBackground = Color(0xFFF6F8FA);

  static const lightSurface = Color(0xFFFFFFFF);

  /// Identical to [lightSurface] by design -- in light mode a raised surface
  /// is separated by shadow, not by a lighter fill. Kept as its own token so
  /// call sites stay symmetrical across themes.
  static const lightSurfaceRaised = Color(0xFFFFFFFF);

  static const lightBorder = Color(0xFFE2E8F0);

  /// Deep slate rather than black -- softer against a near-white ground.
  static const lightTextPrimary = Color(0xFF0F172A);

  static const lightTextSecondary = Color(0xFF64748B);

  /// A darker amber than [darkBrand]: #F59E0B fails contrast on white.
  static const lightBrand = Color(0xFFD97706);

  static const lightPositive = Color(0xFF0D9488);

  static const lightNegative = Color(0xFFE11D48);

  // ---------------------------------------------------------- fixed/utility ---
  // Theme-invariant utility colours: not part of the semantic palette above
  // (nothing here means "profit" or "brand"), just fixed values `no_raw_colors_test.dart`
  // would otherwise force every call site to spell out as `Colors.transparent`
  // / `Colors.white` / etc.

  static const transparent = Color(0x00000000);
  static const white = Color(0xFFFFFFFF);
  static const black87 = Color(0xDD000000);
  static const white70 = Color(0xB3FFFFFF);

  /// Non-semantic categorical accents -- Settings sections and similar
  /// grouping UI that needs several visually distinct colours with no
  /// profit/loss/brand meaning attached to any one of them. Values match the
  /// Material named colours they replace, so migrating a call site off
  /// `Colors.indigo` etc. is a repaint-free rename.
  static const categoryIndigo = Color(0xFF3F51B5);
  static const categoryBlue = Color(0xFF2196F3);
  static const categoryPurple = Color(0xFF9C27B0);
  static const categoryBlueGrey = Color(0xFF607D8B);

  /// Market Sessions. Cyan rather than reusing one of the four above so the
  /// sessions screen reads as its own thing next to Structure Map
  /// (blue-grey) and Alerts (purple) in the same list. Carries no
  /// profit/loss meaning -- a session opening is neither good nor bad.
  static const categoryCyan = Color(0xFF00BCD4);
}
