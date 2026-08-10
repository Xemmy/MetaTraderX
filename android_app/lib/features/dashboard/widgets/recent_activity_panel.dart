import 'package:flutter/material.dart';

import '../../../core/analytics/execution_latency.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/grid_cycle.dart';
import '../../../core/models/trade_update.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_context.dart';

class RecentActivityPanel extends StatelessWidget {
  const RecentActivityPanel({
    super.key,
    required this.updates,
    this.gridCycles = const [],
    this.basketStatus,
    this.onCloseRunner,
  });

  final List<TradeUpdatePayload> updates;

  /// Scalp Grid cycles banked on this account, newest first. Shown above the
  /// trade updates rather than merged into them: a banked cycle is the reason
  /// a whole grid's worth of legs left the Positions tab at once, and the
  /// individual closes below carry no hint that the grid ordered them.
  final List<GridCycle> gridCycles;

  /// Null until the first BASKET_STATUS broadcast -- drives the "Open
  /// Positions" subsection (floating P&L, costs, Close Runner action).
  final BasketStatusPayload? basketStatus;

  /// Called with a Runner position's ticket after the user confirms closing
  /// it. Null hides the action entirely (e.g. while disconnected).
  final ValueChanged<int>? onCloseRunner;

  @override
  Widget build(BuildContext context) {
    final positions = basketStatus?.positions ?? const [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (positions.isNotEmpty) ...[
          Text('Open Positions', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          for (final position in positions)
            _OpenPositionRow(position: position, onCloseRunner: onCloseRunner),
          const Divider(height: 24),
        ],
        if (gridCycles.isNotEmpty) ...[
          Text('Grid Cycles', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          for (final cycle in gridCycles) _GridCycleRow(cycle: cycle),
          const Divider(height: 24),
        ],
        if (updates.isEmpty)
          const Text('No trade activity yet.')
        else
          for (final update in updates) _ActivityRow(update: update),
      ],
    );
  }
}

/// One banked Scalp Grid cycle. Reports what it banked against the peak it
/// was trailing, because those two numbers together are the only way to tell
/// a target hit from a give-back close that took what it could get.
class _GridCycleRow extends StatelessWidget {
  const _GridCycleRow({required this.cycle});

  final GridCycle cycle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pnlColor = context.tokens.pnl(cycle.realizedProfit);
    final (String reasonLabel, IconData icon) = switch (cycle.reason) {
      GridCycleReason.target => ('profit target', Icons.flag_circle_outlined),
      GridCycleReason.trail => ('give-back lock', Icons.trending_down),
    };
    final time = DateTime.fromMillisecondsSinceEpoch(cycle.timestamp);
    final timeLabel = '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    final followUp = cycle.isFinalCycle
        ? 'grid finished'
        : '${cycle.cyclesRemaining} cycle${cycle.cyclesRemaining == 1 ? '' : 's'} left -- re-armed, waiting for its range';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: pnlColor, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Grid cycle ${cycle.cycle}/${cycle.cyclesTotal} closed on $reasonLabel',
                  style: theme.textTheme.bodyMedium,
                ),
                Text(
                  'peak ${cycle.peakProfit.toStringAsFixed(2)} · $followUp',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
              ],
            ),
          ),
          Text(cycle.realizedProfit.toStringAsFixed(2), style: theme.textTheme.titleSmall?.copyWith(color: pnlColor)),
          const SizedBox(width: 8),
          Text(timeLabel, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
        ],
      ),
    );
  }
}

class _OpenPositionRow extends StatelessWidget {
  const _OpenPositionRow({required this.position, required this.onCloseRunner});

  final BasketPosition position;
  final ValueChanged<int>? onCloseRunner;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pnlColor = context.tokens.pnl(position.floatingPnl);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${position.symbol} · ${position.tranche} · #${position.ticket}', style: theme.textTheme.bodyMedium),
                Text(
                  // Unmanaged positions appear in this list too (BASKET_STATUS
                  // reports them read-only), and they carry no controls -- the
                  // Close Runner button below can never apply, since their
                  // tranche is "Manual" rather than "C-Runner". Say so, rather
                  // than letting them read as EA-owned trades.
                  position.isManaged
                      ? 'swap ${position.swap.toStringAsFixed(2)} · comm ${position.commission.toStringAsFixed(2)}'
                      : 'not EA-managed · swap ${position.swap.toStringAsFixed(2)} · comm ${position.commission.toStringAsFixed(2)}',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
              ],
            ),
          ),
          Text(position.floatingPnl.toStringAsFixed(2), style: theme.textTheme.titleSmall?.copyWith(color: pnlColor)),
          if (position.isRunner && onCloseRunner != null)
            TextButton(
              onPressed: () => _confirmClose(context),
              child: const Text('Close Runner'),
            ),
        ],
      ),
    );
  }

  Future<void> _confirmClose(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Close Runner?'),
        content: Text('This immediately force-closes ${position.symbol} ticket #${position.ticket} at market.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Close Runner')),
        ],
      ),
    );
    if (confirmed == true) onCloseRunner?.call(position.ticket);
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.update});

  final TradeUpdatePayload update;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final (Color color, IconData icon) = switch (update.status) {
      TradeStatus.filled => (tokens.positive, Icons.check_circle_outline),
      TradeStatus.partial => (tokens.brand, Icons.pending_outlined),
      TradeStatus.modified => (AppColors.categoryBlue, Icons.tune),
      TradeStatus.closed => (theme.colorScheme.outline, Icons.flag_outlined),
      TradeStatus.rejected => (theme.colorScheme.error, Icons.error_outline),
      // A grid registered but deliberately not placed -- see the Pending &
      // Blocked section on the Positions tab for the Trade Anyway override.
      TradeStatus.dormant => (tokens.brand, Icons.pause_circle_outline),
    };
    final time = DateTime.fromMillisecondsSinceEpoch(update.timestamp);
    final timeLabel = '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    // Prefer the Phase 7 end-to-end badge (mobile touch -> broker fill) when
    // the EA could trace it; fall back to the EA-only submit->fill latency
    // it always reports, so older bridges/EAs without tracing still show
    // something.
    final executionBadge = formatExecutionLatencyBadge(update);
    final subtitleParts = <String>[
      if (update.tranche != null) update.tranche!,
      if (update.profit != null && update.profit != 0) 'P/L ${update.profit!.toStringAsFixed(2)}',
      if (update.commission != null && update.commission != 0) 'comm ${update.commission!.toStringAsFixed(2)}',
      if (update.swap != null && update.swap != 0) 'swap ${update.swap!.toStringAsFixed(2)}',
      if (executionBadge != null) executionBadge else if (update.latencyMs != null) '${update.latencyMs}ms',
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${update.status.wireValue} · Ticket ${update.ticket}', style: theme.textTheme.bodyMedium),
                if (subtitleParts.isNotEmpty)
                  Text(
                    subtitleParts.join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                  ),
              ],
            ),
          ),
          if (update.price != null) Text(update.price!.toStringAsFixed(5), style: theme.textTheme.bodySmall),
          const SizedBox(width: 8),
          Text(timeLabel, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
        ],
      ),
    );
  }
}
