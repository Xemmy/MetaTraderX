import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/theme_context.dart';
import 'view_memory.dart';

/// A colour-accented, collapsible card for grouping a screen's secondary
/// controls -- the Settings tab's sections are built from these.
///
/// Modelled on the `_ColorAccentExpansionPanel` pattern already used for the
/// Positions tab's Basket Control / Grid Controls panels, including its
/// dark-mode handling: dark mode gets a dark surface fill with the accent
/// reserved for the icon/title/border, never a light pastel fill, which
/// glares badly against a dark surface.
///
/// The addition over that pattern is [forceExpanded], which the Settings
/// search uses to open every section holding a match while a query is
/// active, then release them back to their own state when it clears.
///
/// [accent] used to be a `MaterialColor`, picking a fixed shade per
/// brightness by hand (`.shade300` in dark, `.shade700` in light, ...). It is
/// now a plain token [Color] -- typically `context.tokens.brand`/`positive`,
/// or one of `AppColors`' non-semantic `category*` constants for a
/// settings-style grouping colour with no P&L meaning -- tinted via
/// `AppTokens.fillOf`/`strokeOf` instead of the Material shade ladder.
class CollapsibleSectionCard extends StatelessWidget {
  const CollapsibleSectionCard({
    super.key,
    required this.accent,
    required this.icon,
    required this.title,
    required this.children,
    this.subtitle,
    this.initiallyExpanded = false,
    this.forceExpanded = false,
  });

  final Color accent;
  final IconData icon;
  final String title;
  final String? subtitle;
  final List<Widget> children;

  /// Whether this section starts open on a first build with no search
  /// active. Ignored while [forceExpanded] is set.
  final bool initiallyExpanded;

  /// Forces the section open regardless of what the user last collapsed.
  ///
  /// [ExpansionTile] reads `initiallyExpanded` only when it first builds its
  /// state, so flipping that flag on an existing tile does nothing. Changing
  /// the *key* alongside it is what makes this work: a new key retires the
  /// old state object and builds a fresh tile that honours the new value.
  /// That is deliberate over an ExpansionTileController -- the controller
  /// API has churned across Flutter versions (ExpansionTileController, then
  /// ExpansibleController), and a key swap behaves identically on all of
  /// them.
  final bool forceExpanded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final tokens = context.tokens;
    final panelFill = isDark ? tokens.surfaceRaised : tokens.fillOf(accent);
    final borderColor = tokens.strokeOf(accent);

    return Theme(
      data: theme.copyWith(dividerColor: AppColors.transparent),
      // A Material (not a coloured DecoratedBox) carries the fill: ListTile
      // paints its ink splashes on the nearest Material, so a decorated
      // box in between would hide them (and Flutter asserts on it).
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: panelFill,
          shape: RoundedRectangleBorder(
            side: BorderSide(color: borderColor),
            borderRadius: context.shape.chipRadius,
          ),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            key: ValueKey('section-$title-${forceExpanded ? 'forced' : 'free'}'),
            // A section the trader opened (or shut) stays that way across a
            // tab hop -- and, now, across a Settings search that forced it
            // open in between (core: widgets/view_memory.dart). A forced
            // section neither reads nor writes that memory.
            initiallyExpanded:
                forceExpanded || (rememberedExpansion(context, 'section:$title') ?? initiallyExpanded),
            onExpansionChanged: forceExpanded ? null : (open) => rememberExpansion(context, 'section:$title', open),
            leading: Icon(icon, color: accent),
            iconColor: accent,
            collapsedIconColor: accent,
            title: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(color: accent, fontWeight: FontWeight.bold),
            ),
            subtitle: subtitle != null
                ? Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: accent))
                : null,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
