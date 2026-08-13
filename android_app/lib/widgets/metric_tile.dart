import 'package:flutter/material.dart';

import 'app_card.dart';

/// A label/value stat card: the Dashboard's old Balance/Equity/Spread tiles
/// and `ActivityTab`'s Realized P/L/Win Rate/Latency tiles used to be two
/// near-identical private widgets (`_MetricTile` and `_StatTile`) differing
/// only in the optional [subtitle] and [valueColor] the activity tab needed.
/// This is their merge -- both now pass whichever optional fields they use.
///
/// The Dashboard no longer uses it: those tiles restated balance and equity
/// that the equity hero already carried, and were removed rather than
/// restyled. `ActivityTab`'s stats grid is the remaining caller.
class MetricTile extends StatelessWidget {
  const MetricTile({super.key, required this.label, required this.value, this.subtitle, this.valueColor});

  final String label;
  final String value;

  /// A caption under the value, e.g. "12 closed". Omitted entirely when null,
  /// not rendered as an empty line.
  final String? subtitle;

  /// Tints the value text -- e.g. `tokens.pnl(...)` for a P&L figure. Null
  /// leaves it at the theme's default text colour.
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppCard(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(label, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.outline)),
          const SizedBox(height: 4),
          Text(value, style: theme.textTheme.titleMedium?.copyWith(color: valueColor)),
          if (subtitle != null)
            Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
        ],
      ),
    );
  }
}
