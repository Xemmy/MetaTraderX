import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/trade_update.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/recent_activity_panel.dart';
import '../providers/chart_trading_provider.dart';
import '../widgets/alerts_panel.dart';
import '../widgets/market_watch_panel.dart';
import '../widgets/structure_map_card.dart';

/// Activity tab (CLAUDE.md Phase 1): the Market Watch favorites list
/// (reorderable, chart-per-pair via TradingView -- see MarketWatchPanel),
/// then a historical ledger of realized P&L, win rate, execution
/// slippage/latency, and the raw system/trade log -- the latter all
/// derived from the selected account's recent TRADE_UPDATE broadcasts.
///
/// Also hosts the entry point to the Structure Map screen (Multi-Timeframe
/// Structure & POI Engine), gated behind the `showStructureMap` visibility
/// flag.
class ActivityTab extends ConsumerWidget {
  const ActivityTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(dashboardProvider);
    final showLatency = ref.watch(featureFlagsProvider.select((f) => f.showNetworkLatency));
    final showStructureMap = ref.watch(featureFlagsProvider.select((f) => f.showStructureMap));
    final showAlerts = ref.watch(featureFlagsProvider.select((f) => f.showAlerts));
    final structure = ref.watch(mtfStructureProvider);
    final stats = _ActivityStats.from(state.recentTradeUpdates);

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Market Watch', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const MarketWatchPanel(),
          if (showAlerts) ...[
            const SizedBox(height: 24),
            const AlertsPanel(),
          ],
          if (showStructureMap) ...[
            const SizedBox(height: 24),
            Text('Structure Map', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            StructureMapCard(structure: structure),
          ],
          const SizedBox(height: 24),
          _StatsGrid(stats: stats, showLatency: showLatency),
          const SizedBox(height: 24),
          Text('Execution Log', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          RecentActivityPanel(updates: state.recentTradeUpdates, gridCycles: state.recentGridCycles),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _ActivityStats {
  const _ActivityStats({
    required this.realizedPnl,
    required this.winRatePercent,
    required this.closedCount,
    required this.avgLatencyMs,
    required this.maxLatencyMs,
  });

  factory _ActivityStats.from(List<TradeUpdatePayload> updates) {
    double realized = 0;
    int wins = 0;
    int closed = 0;
    final latencies = <int>[];

    for (final update in updates) {
      if (update.profit != null) realized += update.profit!;
      if (update.status == TradeStatus.closed) {
        closed++;
        if ((update.profit ?? 0) > 0) wins++;
      }
      if (update.latencyMs != null) latencies.add(update.latencyMs!);
    }

    final winRate = closed == 0 ? null : (wins / closed) * 100;
    final avgLatency = latencies.isEmpty ? null : latencies.reduce((a, b) => a + b) / latencies.length;
    final maxLatency = latencies.isEmpty ? null : latencies.reduce((a, b) => a > b ? a : b);

    return _ActivityStats(
      realizedPnl: realized,
      winRatePercent: winRate,
      closedCount: closed,
      avgLatencyMs: avgLatency,
      maxLatencyMs: maxLatency,
    );
  }

  final double realizedPnl;
  final double? winRatePercent;
  final int closedCount;
  final double? avgLatencyMs;
  final int? maxLatencyMs;
}

class _StatsGrid extends StatelessWidget {
  const _StatsGrid({required this.stats, required this.showLatency});

  final _ActivityStats stats;
  final bool showLatency;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pnlColor = stats.realizedPnl >= 0 ? Colors.green : theme.colorScheme.error;

    final tiles = <Widget>[
      _StatTile(label: 'Realized P/L', value: stats.realizedPnl.toStringAsFixed(2), valueColor: pnlColor),
      _StatTile(
        label: 'Win Rate',
        value: stats.winRatePercent == null ? '--' : '${stats.winRatePercent!.toStringAsFixed(0)}%',
        subtitle: '${stats.closedCount} closed',
      ),
      if (showLatency) ...[
        _StatTile(label: 'Avg Latency', value: stats.avgLatencyMs == null ? '--' : '${stats.avgLatencyMs!.toStringAsFixed(0)} ms'),
        _StatTile(label: 'Max Latency', value: stats.maxLatencyMs == null ? '--' : '${stats.maxLatencyMs} ms'),
      ],
    ];

    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      childAspectRatio: 2.4,
      crossAxisSpacing: 12,
      mainAxisSpacing: 12,
      children: tiles,
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.value, this.subtitle, this.valueColor});

  final String label;
  final String value;
  final String? subtitle;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
      ),
    );
  }
}
