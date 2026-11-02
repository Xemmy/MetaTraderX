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

  // ------------------------------------------------ alternate designs ---
  // Settings > Appearance > Design. Each is a complete dark + light palette
  // in the same nine semantic slots as the classic one above, plus an
  // on-brand text colour and a second accent the design uses for gradients.
  // The classic palette above stays the default and is untouched by these
  // (design_token_parity_test.dart pins it against the React spec).

  // Midnight: deep navy, electric sky-blue brand, indigo accent.
  static const midnightDarkBackground = Color(0xFF070B18);
  static const midnightDarkSurface = Color(0xFF0E1528);
  static const midnightDarkSurfaceRaised = Color(0xFF16203A);
  static const midnightDarkBorder = Color(0xFF243152);
  static const midnightDarkTextPrimary = Color(0xFFF1F5FF);
  static const midnightDarkTextSecondary = Color(0xFF8A97B8);
  static const midnightDarkBrand = Color(0xFF38BDF8);
  static const midnightDarkBrandAlt = Color(0xFF818CF8);
  static const midnightDarkOnBrand = Color(0xFF04121F);
  static const midnightDarkPositive = Color(0xFF34D399);
  static const midnightDarkNegative = Color(0xFFFB7185);
  static const midnightDarkHeroStart = Color(0xFF0F1A33);
  static const midnightDarkHeroEnd = Color(0xFF142B55);

  static const midnightLightBackground = Color(0xFFEEF3FB);
  static const midnightLightSurface = Color(0xFFFFFFFF);
  static const midnightLightSurfaceRaised = Color(0xFFFFFFFF);
  static const midnightLightBorder = Color(0xFFD6E0F0);
  static const midnightLightTextPrimary = Color(0xFF0B1530);
  static const midnightLightTextSecondary = Color(0xFF5B6B8C);
  static const midnightLightBrand = Color(0xFF0284C7);
  static const midnightLightBrandAlt = Color(0xFF4F46E5);
  static const midnightLightOnBrand = Color(0xFFFFFFFF);
  static const midnightLightPositive = Color(0xFF059669);
  static const midnightLightNegative = Color(0xFFE11D48);
  static const midnightLightHeroStart = Color(0xFFFFFFFF);
  static const midnightLightHeroEnd = Color(0xFFE3EDFC);

  // Carbon: true-black OLED ground, lime brand, cyan accent. Terminal-dense.
  static const carbonDarkBackground = Color(0xFF000000);
  static const carbonDarkSurface = Color(0xFF0B0B0B);
  static const carbonDarkSurfaceRaised = Color(0xFF151515);
  static const carbonDarkBorder = Color(0xFF262626);
  static const carbonDarkTextPrimary = Color(0xFFF5F5F5);
  static const carbonDarkTextSecondary = Color(0xFF8C8C8C);
  static const carbonDarkBrand = Color(0xFFA3E635);
  static const carbonDarkBrandAlt = Color(0xFF22D3EE);
  static const carbonDarkOnBrand = Color(0xFF000000);
  static const carbonDarkPositive = Color(0xFF22C55E);
  static const carbonDarkNegative = Color(0xFFEF4444);

  static const carbonLightBackground = Color(0xFFF4F4F5);
  static const carbonLightSurface = Color(0xFFFFFFFF);
  static const carbonLightSurfaceRaised = Color(0xFFFFFFFF);
  static const carbonLightBorder = Color(0xFFE4E4E7);
  static const carbonLightTextPrimary = Color(0xFF09090B);
  static const carbonLightTextSecondary = Color(0xFF71717A);
  static const carbonLightBrand = Color(0xFF4D7C0F);
  static const carbonLightBrandAlt = Color(0xFF0E7490);
  static const carbonLightOnBrand = Color(0xFFFFFFFF);
  static const carbonLightPositive = Color(0xFF15803D);
  static const carbonLightNegative = Color(0xFFDC2626);

  // Aurora: indigo night, violet brand, teal accent, soft large radii.
  static const auroraDarkBackground = Color(0xFF0C0A1D);
  static const auroraDarkSurface = Color(0xFF15122B);
  static const auroraDarkSurfaceRaised = Color(0xFF1E1A3A);
  static const auroraDarkBorder = Color(0xFF2E2856);
  static const auroraDarkTextPrimary = Color(0xFFF5F3FF);
  static const auroraDarkTextSecondary = Color(0xFFA29BC7);
  static const auroraDarkBrand = Color(0xFFA78BFA);
  static const auroraDarkBrandAlt = Color(0xFF2DD4BF);
  static const auroraDarkOnBrand = Color(0xFF140B33);
  static const auroraDarkPositive = Color(0xFF4ADE80);
  static const auroraDarkNegative = Color(0xFFFB7185);
  static const auroraDarkHeroStart = Color(0xFF251C4D);
  static const auroraDarkHeroMid = Color(0xFF1A1740);
  static const auroraDarkHeroEnd = Color(0xFF0F2E3A);

  static const auroraLightBackground = Color(0xFFF5F3FF);
  static const auroraLightSurface = Color(0xFFFFFFFF);
  static const auroraLightSurfaceRaised = Color(0xFFFFFFFF);
  static const auroraLightBorder = Color(0xFFE4DEFA);
  static const auroraLightTextPrimary = Color(0xFF1E1B4B);
  static const auroraLightTextSecondary = Color(0xFF6B6493);
  static const auroraLightBrand = Color(0xFF7C3AED);
  static const auroraLightBrandAlt = Color(0xFF0D9488);
  static const auroraLightOnBrand = Color(0xFFFFFFFF);
  static const auroraLightPositive = Color(0xFF16A34A);
  static const auroraLightNegative = Color(0xFFE11D48);
  static const auroraLightHeroStart = Color(0xFFFFFFFF);
  static const auroraLightHeroMid = Color(0xFFF1ECFF);
  static const auroraLightHeroEnd = Color(0xFFE6F7F5);

  // Chronograph: a precision instrument. Obsidian dial, warm ivory figures,
  // gilt amber indices (close to the classic brand, so the app still reads
  // as itself). The ground is near-black because OLED pixels showing it
  // draw almost no power. Profit and loss differ in lightness as well as
  // hue, so they stay apart for colour-blind traders too.
  static const chronographDarkBackground = Color(0xFF07080A);
  static const chronographDarkSurface = Color(0xFF0F1115);
  static const chronographDarkSurfaceRaised = Color(0xFF171A20);
  static const chronographDarkBorder = Color(0xFF252932);
  static const chronographDarkTextPrimary = Color(0xFFF3F0E8);
  static const chronographDarkTextSecondary = Color(0xFF969AA3);
  static const chronographDarkBrand = Color(0xFFE8B04E);
  static const chronographDarkBrandAlt = Color(0xFFF6DDA8);
  static const chronographDarkOnBrand = Color(0xFF1A1206);
  static const chronographDarkPositive = Color(0xFF5BD6A0);
  static const chronographDarkNegative = Color(0xFFFF7A6B);

  /// Minute-track ticks on the dials. Decoration only -- too dim for text.
  static const chronographDarkTick = Color(0xFF5B606A);

  /// The shadowed end of the crown's gilt gradient.
  static const chronographDarkBrandDeep = Color(0xFFB07C2A);

  static const chronographLightBackground = Color(0xFFEDEFF2);
  static const chronographLightSurface = Color(0xFFFFFFFF);
  static const chronographLightSurfaceRaised = Color(0xFFF5F6F8);
  static const chronographLightBorder = Color(0xFFD8DCE2);
  static const chronographLightTextPrimary = Color(0xFF101217);
  static const chronographLightTextSecondary = Color(0xFF575D68);

  /// A deeper gilt than the dark dial's: #E8B04E fails contrast on white.
  static const chronographLightBrand = Color(0xFF8A5D0C);
  static const chronographLightBrandAlt = Color(0xFFD9A646);
  static const chronographLightOnBrand = Color(0xFFFFFFFF);
  static const chronographLightPositive = Color(0xFF0A6B49);
  static const chronographLightNegative = Color(0xFFC63A2A);
  static const chronographLightTick = Color(0xFFA0A6B0);
  static const chronographLightBrandDeep = Color(0xFF6E4708);

  // ---------------------------------------------------------- fixed/utility ---
  // Theme-invariant utility colours: not part of the semantic palette above
  // (nothing here means "profit" or "brand"), just fixed values `no_raw_colors_test.dart`
  // would otherwise force every call site to spell out as `Colors.transparent`
  // / `Colors.white` / etc.

  static const transparent = Color(0x00000000);
  static const white = Color(0xFFFFFFFF);
  static const black = Color(0xFF000000);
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
