import 'package:flutter/material.dart';

import '../core/theme/theme_context.dart';

/// A compact, tappable, colour-accented header for a panel whose BODY is
/// rendered elsewhere (by the caller), not inside this widget.
///
/// Exists so two panels can show their headers side-by-side in a [Row] while
/// each panel's body still renders full-width in the [Column] underneath --
/// [ExpansionTile] (which every other collapsible panel in this app uses,
/// see [CollapsibleSectionCard] / `ColorAccentExpansionPanel`) bundles header
/// and body into one collapsing unit, so it cannot be split across that
/// layout. The Positions tab's Emergency Actions and Basket Control panels
/// are the first case where the body genuinely needs full width (a
/// multi-field form for Basket Control) while the header can afford to share
/// a row with a sibling.
///
/// Same fill/border derivation as `ColorAccentExpansionPanel` --
/// `AppTokens.fillOf`/`strokeOf` in light mode, a flat `surfaceRaised` in
/// dark mode -- so a collapsed header looks like the same family of control.
class PanelToggleHeader extends StatelessWidget {
  const PanelToggleHeader({
    super.key,
    required this.accent,
    required this.icon,
    required this.title,
    required this.expanded,
    required this.onTap,
    this.collapsedHint,
  });

  final Color accent;
  final IconData icon;
  final String title;

  /// One-line summary shown only while collapsed (e.g. "5 actions"), so
  /// nothing about what the panel holds is hidden purely by being closed.
  final String? collapsedHint;

  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isDark = theme.brightness == Brightness.dark;
    final panelFill = isDark ? tokens.surfaceRaised : tokens.fillOf(accent);
    final borderColor = tokens.strokeOf(accent);

    return Material(
      color: panelFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          // 44px minimum touch target even when the title is short.
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(icon, color: accent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: accent,
                          fontWeight: FontWeight.bold,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (!expanded && collapsedHint != null)
                        Text(
                          collapsedHint!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: accent,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                AnimatedRotation(
                  turns: expanded ? 0.5 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: Icon(
                    Icons.keyboard_arrow_down,
                    color: accent,
                    size: 18,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
