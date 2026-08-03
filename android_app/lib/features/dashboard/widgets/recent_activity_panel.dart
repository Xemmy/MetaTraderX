import 'package:flutter/material.dart';

import '../../../core/analytics/execution_latency.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/trade_update.dart';

class RecentActivityPanel extends StatelessWidget {
  const RecentActivityPanel({
    super.key,
    required this.updates,
    this.basketStatus,
    this.onCloseRunner,
  });

  final List<TradeUpdatePayload> updates;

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
        if (updates.isEmpty)
          const Text('No trade activity yet.')
        else
          for (final update in updates) _ActivityRow(update: update),
      ],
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
    final pnlColor = position.floatingPnl >= 0 ? Colors.green : theme.colorScheme.error;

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
                  'swap ${position.swap.toStringAsFixed(2)} · comm ${position.commission.toStringAsFixed(2)}',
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
    final (Color color, IconData icon) = switch (update.status) {
      TradeStatus.filled => (Colors.green, Icons.check_circle_outline),
      TradeStatus.partial => (Colors.amber, Icons.pending_outlined),
      TradeStatus.modified => (Colors.blueAccent, Icons.tune),
      TradeStatus.closed => (theme.colorScheme.outline, Icons.flag_outlined),
      TradeStatus.rejected => (theme.colorScheme.error, Icons.error_outline),
      // A grid registered but deliberately not placed -- see the Pending &
      // Blocked section on the Positions tab for the Trade Anyway override.
      TradeStatus.dormant => (Colors.amber, Icons.pause_circle_outline),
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
