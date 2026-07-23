import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/basket_status.dart';
import '../../dashboard/providers/dashboard_providers.dart';

/// Positions tab (CLAUDE.md Phase 1): an expandable list subscribed to the
/// WSS trade state stream (via [dashboardProvider]'s BASKET_STATUS-derived
/// state), grouped by orderId so each pair expands to show Tranche A/B/C
/// with individual floating P&L. Swipe left to close a leg, swipe right to
/// inspect/edit it.
class PositionsTab extends ConsumerWidget {
  const PositionsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final positions = state.basketStatus?.positions ?? const <BasketPosition>[];

    if (positions.isEmpty) {
      return const Center(child: Text('No open positions.'));
    }

    final grouped = <String, List<BasketPosition>>{};
    for (final position in positions) {
      grouped.putIfAbsent(position.orderId.isEmpty ? position.symbol : position.orderId, () => []).add(position);
    }

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          for (final entry in grouped.entries)
            _PositionGroupCard(
              groupKey: entry.key,
              positions: entry.value,
              onClose: notifier.closePosition,
            ),
        ],
      ),
    );
  }
}

class _PositionGroupCard extends StatelessWidget {
  const _PositionGroupCard({required this.groupKey, required this.positions, required this.onClose});

  final String groupKey;
  final List<BasketPosition> positions;
  final ValueChanged<int> onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPnl = positions.fold<double>(0, (sum, p) => sum + p.floatingPnl);
    final pnlColor = totalPnl >= 0 ? Colors.green : theme.colorScheme.error;
    final symbol = positions.first.symbol;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ExpansionTile(
        title: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(child: Text('$symbol · $groupKey', overflow: TextOverflow.ellipsis)),
            Text(totalPnl.toStringAsFixed(2), style: theme.textTheme.titleSmall?.copyWith(color: pnlColor)),
          ],
        ),
        subtitle: Text('${positions.length} tranche(s) open'),
        children: [
          for (final position in positions) _TranchePositionRow(position: position, onClose: onClose),
        ],
      ),
    );
  }
}

class _TranchePositionRow extends StatelessWidget {
  const _TranchePositionRow({required this.position, required this.onClose});

  final BasketPosition position;
  final ValueChanged<int> onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pnlColor = position.floatingPnl >= 0 ? Colors.green : theme.colorScheme.error;

    return Dismissible(
      key: ValueKey('position-${position.ticket}'),
      direction: DismissDirection.horizontal,
      background: _SwipeBackground(alignment: Alignment.centerLeft, color: Colors.blueAccent, icon: Icons.edit, label: 'Edit'),
      secondaryBackground: _SwipeBackground(
        alignment: Alignment.centerRight,
        color: theme.colorScheme.error,
        icon: Icons.close,
        label: 'Close',
      ),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.endToStart) {
          await _confirmClose(context);
        } else {
          await _showEditSheet(context);
        }
        // The row is never actually removed by the swipe itself -- it
        // disappears from the list on its own once the next BASKET_STATUS
        // broadcast confirms the position is gone.
        return false;
      },
      child: ListTile(
        dense: true,
        title: Text('${position.tranche} · #${position.ticket}'),
        subtitle: Text(
          'swap ${position.swap.toStringAsFixed(2)} · comm ${position.commission.toStringAsFixed(2)}',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
        ),
        trailing: Text(position.floatingPnl.toStringAsFixed(2), style: theme.textTheme.titleSmall?.copyWith(color: pnlColor)),
      ),
    );
  }

  Future<void> _confirmClose(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Close position?'),
        content: Text('This immediately force-closes ${position.symbol} ${position.tranche} ticket #${position.ticket} at market.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Close')),
        ],
      ),
    );
    if (confirmed == true) onClose(position.ticket);
  }

  Future<void> _showEditSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${position.symbol} · ${position.tranche}', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text('Ticket #${position.ticket}', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
                const SizedBox(height: 16),
                _EditSheetRow(label: 'Floating P/L', value: position.floatingPnl.toStringAsFixed(2)),
                _EditSheetRow(label: 'Swap', value: position.swap.toStringAsFixed(2)),
                _EditSheetRow(label: 'Commission', value: position.commission.toStringAsFixed(2)),
                const SizedBox(height: 16),
                Text(
                  'Stop-loss/take-profit are managed automatically by the EA '
                  '(FIBL, Global Basket Breakeven, Chandelier trail on the Runner leg). '
                  'Manual SL/TP editing from here is not yet wired to the bridge -- use '
                  'Close below to force-exit this leg instead.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonal(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: const Text('Close sheet'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _EditSheetRow extends StatelessWidget {
  const _EditSheetRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.outline)),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class _SwipeBackground extends StatelessWidget {
  const _SwipeBackground({required this.alignment, required this.color, required this.icon, required this.label});

  final Alignment alignment;
  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: color,
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (alignment == Alignment.centerRight) ...[Text(label, style: const TextStyle(color: Colors.white)), const SizedBox(width: 8)],
          Icon(icon, color: Colors.white),
          if (alignment == Alignment.centerLeft) ...[const SizedBox(width: 8), Text(label, style: const TextStyle(color: Colors.white))],
        ],
      ),
    );
  }
}
