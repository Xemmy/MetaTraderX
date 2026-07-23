import 'package:flutter/material.dart';

import '../../../core/models/trade_update.dart';

class RecentActivityPanel extends StatelessWidget {
  const RecentActivityPanel({super.key, required this.updates});

  final List<TradeUpdatePayload> updates;

  @override
  Widget build(BuildContext context) {
    if (updates.isEmpty) {
      return const Text('No trade activity yet.');
    }
    return Column(
      children: [for (final update in updates) _ActivityRow(update: update)],
    );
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
    };
    final time = DateTime.fromMillisecondsSinceEpoch(update.timestamp);
    final timeLabel = '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text('${update.status.wireValue} · Ticket ${update.ticket}', style: theme.textTheme.bodyMedium),
          ),
          if (update.price != null) Text(update.price!.toStringAsFixed(5), style: theme.textTheme.bodySmall),
          const SizedBox(width: 8),
          Text(timeLabel, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
        ],
      ),
    );
  }
}
