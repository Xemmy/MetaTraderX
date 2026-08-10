import 'package:flutter/material.dart';

import '../core/theme/app_spacing.dart';

/// The app's default card shell: `Card` (already token-styled by
/// [CardThemeData] in `app_theme.dart`) plus the padding every card-shaped
/// panel in this codebase repeats by hand. Extracted from the four
/// once-duplicated private `_SectionCard`/`_MetricTile`/`_StatTile` classes
/// (see `app_section_card.dart` and `metric_tile.dart`), and available for
/// any new card that doesn't need a title row.
class AppCard extends StatelessWidget {
  const AppCard({super.key, required this.child, this.padding = AppSpacing.cardPadding, this.margin});

  final Widget child;
  final EdgeInsetsGeometry padding;

  /// Defaults to `Card`'s own zero margin (set in `app_theme.dart`'s
  /// `CardThemeData`) -- most call sites sit inside a `ListView` that already
  /// spaces its children with an explicit `SizedBox`.
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: margin,
      child: Padding(padding: padding, child: child),
    );
  }
}
