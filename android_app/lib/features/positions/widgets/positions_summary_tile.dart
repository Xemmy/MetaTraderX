import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../widgets/app_card.dart';

/// The Positions screen's glance line: floating P&L across every leg, how
/// much is open, and how many positions and resting orders there are.
///
/// [compact] (the S size) keeps just the P&L and the position count, for a
/// half-width tile.
class PositionsSummaryTile extends StatelessWidget {
  const PositionsSummaryTile({
    super.key,
    required this.positions,
    required this.pendingCount,
    required this.currency,
    this.compact = false,
  });

  final List<BasketPosition> positions;
  final int pendingCount;
  final String? currency;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    // Every leg, managed and hand-opened -- exposure does not care which
    // magic number opened a position. Swap and commission included, same as
    // every other floating figure in the app.
    final floating = positions.fold<double>(0, (sum, p) => sum + p.floatingPnl + p.swap + p.commission);
    final lots = positions.fold<double>(0, (sum, p) => sum + (p.volume ?? 0));
    final numeric = AppTypography.numericFeatures;

    final pnl = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('FLOATING P&L', style: context.text.labelSmall),
        const SizedBox(height: 2),
        Text(
          positions.isEmpty ? '--' : formatMoney(floating, currency),
          key: const ValueKey('positions-summary-pnl'),
          style: (compact ? context.text.titleLarge : context.text.headlineSmall)?.copyWith(
            color: positions.isEmpty ? tokens.textSecondary : tokens.pnl(floating),
            fontFeatures: numeric,
          ),
        ),
      ],
    );

    Widget figure(String label, String value) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.labelSmall),
        Text(value, style: context.text.titleSmall?.copyWith(fontFeatures: numeric)),
      ],
    );

    return AppCard(
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [pnl, AppSpacing.gapSm, figure('POSITIONS', '${positions.length}')],
            )
          : Row(
              children: [
                Expanded(flex: 3, child: pnl),
                Expanded(flex: 2, child: figure('OPEN LOTS', lots.toStringAsFixed(2))),
                Expanded(flex: 2, child: figure('POSITIONS', '${positions.length}')),
                Expanded(flex: 2, child: figure('PENDING', '$pendingCount')),
              ],
            ),
    );
  }
}
