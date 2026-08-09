import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/utils/position_average_calculator.dart';
import '../../../core/utils/price_format.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// Per-pair average entry, one block per (symbol, side).
///
/// Answers "what did I actually pay for my XAUUSD?" when a position was built
/// up over several fills at different prices -- the figure MT5 shows per
/// ticket but never for the pair as a whole.
///
/// BUY and SELL are shown side by side rather than merged. On a hedging
/// account both can be open on one symbol at once, and a blended average
/// across them would describe no exposure anyone holds. Grouping is by pair
/// rather than by deploy for the same reason: two grids and a manual trade on
/// XAUUSD are one position in the trader's head, and three averages would
/// answer a question nobody asked.
class PairAveragesSection extends StatelessWidget {
  const PairAveragesSection({
    super.key,
    required this.positions,
    required this.title,
    this.onModifySide,
    this.enabled = true,
  });

  final List<BasketPosition> positions;

  /// Names whose positions these are. Managed and hand-opened are rendered as
  /// separate sections rather than pooled, matching the split the rest of the
  /// app keeps (totalFloatingPnl deliberately excludes hand-opened trades).
  final String title;

  /// Opens the SL/TP editor scoped to this symbol AND side. Null hides the
  /// control -- hand-opened positions are reported read-only, and every EA
  /// write path refuses them.
  final void Function(String symbol, OrderSide side)? onModifySide;

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final averages = averagesBySymbolAndSide(positions);
    if (averages.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.functions, size: 16, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(title, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
                ),
                const FeatureInfoIcon(
                  title: 'Average entry per pair',
                  explanation:
                      'When a position is built up over several fills, each ticket keeps its own entry '
                      'price. This is what the pair cost you as a whole: every fill weighted by its lot '
                      'size, so a bigger fill pulls the average further toward its price.\n\n'
                      'Buys and sells are listed separately. They make money in opposite directions, so '
                      'one blended number across both would describe no position you actually hold.\n\n'
                      'The distance shown is how far price still has to move in that side\'s favour to '
                      'reach the average. Reaching it clears the PRICE difference only — swap and '
                      'commission are charged on top, so the cost line beside it is what still has to be '
                      'earned before you are genuinely flat.',
                  example: 'Bought 1.00 lot at 20 and 2.00 lots at 10:\n'
                      '  (20 x 1 + 10 x 2) / 3 = 13.333\n'
                      'Not 15 — the 10 carries twice the size.',
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final side in averages) ...[
              _SideRow(
                side: side,
                enabled: enabled,
                onModify: onModifySide == null
                    ? null
                    : () => onModifySide!(side.symbol, side.direction),
              ),
              if (side != averages.last) const Divider(height: 18),
            ],
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }
}

class _SideRow extends StatelessWidget {
  const _SideRow({required this.side, required this.enabled, this.onModify});

  final PositionSideAverage side;
  final bool enabled;
  final VoidCallback? onModify;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isBuy = side.direction == OrderSide.buy;
    final sideColor = isBuy ? Colors.green.shade600 : Colors.red.shade600;
    final distance = side.distanceToBreakeven;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: sideColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                isBuy ? 'BUY' : 'SELL',
                style: theme.textTheme.labelSmall?.copyWith(color: sideColor, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${side.symbol}  ·  ${side.totalVolume.toStringAsFixed(2)} lots'
                '${side.legCount > 1 ? ' over ${side.legCount} fills' : ''}',
                style: theme.textTheme.bodyMedium,
              ),
            ),
            if (onModify != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: 'Set SL/TP for these ${isBuy ? 'buys' : 'sells'}',
                icon: const Icon(Icons.tune),
                onPressed: enabled ? onModify : null,
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          'Average entry ${formatQuoteDistance(side.weightedAverageEntry)}',
          style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
        if (distance != null) ...[
          const SizedBox(height: 2),
          Text(
            distance > 0
                ? '${formatQuoteDistance(distance)} still to go — price must '
                    '${isBuy ? 'rise' : 'fall'} that far to reach it'
                : 'Past it by ${formatQuoteDistance(distance.abs())}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: distance > 0 ? theme.colorScheme.onSurfaceVariant : Colors.green.shade600,
            ),
          ),
        ],
        const SizedBox(height: 2),
        // The cost line. Reaching the average entry clears the PRICE
        // difference only -- MT5's POSITION_PROFIT excludes swap and
        // commission, so a side sitting exactly on its average is still down
        // by these. Shown beside the figure rather than folded into it, the
        // same way bankedCost sits beside a rescue's banked profit.
        Text(
          side.costs != 0
              ? 'P/L ${side.grossPnl.toStringAsFixed(2)} on price, '
                  '${side.costs.toStringAsFixed(2)} in swap and commission '
                  '→ ${side.netPnl.toStringAsFixed(2)} net'
              : 'P/L ${side.netPnl.toStringAsFixed(2)}',
          style: theme.textTheme.bodySmall?.copyWith(
            color: side.isNetPositive ? Colors.green.shade600 : theme.colorScheme.error,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (side.excludedLegs > 0) ...[
          const SizedBox(height: 2),
          // Never present a partial average as the whole one.
          Text(
            'Average covers ${side.legCount - side.excludedLegs} of ${side.legCount} fills — '
            'this EA build does not report an entry price for the ${side.excludedLegs == 1 ? 'other' : 'others'}.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
      ],
    );
  }
}
