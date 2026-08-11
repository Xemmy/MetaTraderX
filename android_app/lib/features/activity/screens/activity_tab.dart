import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/equity_history.dart';
import '../../../core/models/grid_cycle.dart';
import '../../../core/models/regime_history.dart';
import '../../../core/models/trade_update.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/charts/gradient_line_chart.dart';
import '../../../widgets/charts/regime_timeline_bar.dart';
import '../../../widgets/charts/ring_progress_chart.dart';
import '../../../widgets/charts/segmented_bar_chart.dart';
import '../../../widgets/metric_tile.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_state.dart';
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
          Text('Performance', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _PerformanceSection(state: state),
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
    final pnlColor = context.tokens.pnl(stats.realizedPnl);

    final tiles = <Widget>[
      MetricTile(label: 'Realized P/L', value: stats.realizedPnl.toStringAsFixed(2), valueColor: pnlColor),
      MetricTile(
        label: 'Win Rate',
        value: stats.winRatePercent == null ? '--' : '${stats.winRatePercent!.toStringAsFixed(0)}%',
        subtitle: '${stats.closedCount} closed',
      ),
      if (showLatency) ...[
        MetricTile(label: 'Avg Latency', value: stats.avgLatencyMs == null ? '--' : '${stats.avgLatencyMs!.toStringAsFixed(0)} ms'),
        MetricTile(label: 'Max Latency', value: stats.maxLatencyMs == null ? '--' : '${stats.maxLatencyMs} ms'),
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

/// Phase 13b Analytics: full equity curve, grid-cycle win rate, per-symbol
/// performance and the regime timeline -- the visual counterpart to
/// [_StatsGrid]'s numbers, in the same card language `dashboard_tab.dart`'s
/// Equity Hero / Risk Rings / Exposure cards already established.
class _PerformanceSection extends StatelessWidget {
  const _PerformanceSection({required this.state});

  final DashboardState state;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _EquityCurveCard(history: state.equityHistory),
        const SizedBox(height: 12),
        _GridCycleRingCard(cycles: state.recentGridCycles),
        const SizedBox(height: 12),
        _SymbolPerformanceCard(positions: state.basketStatus?.positions ?? const []),
        const SizedBox(height: 12),
        _RegimeTimelineCard(history: state.regimeHistory),
      ],
    );
  }
}

/// Shared card chrome for every [_PerformanceSection] card -- lifted out
/// rather than repeated four times, unlike `dashboard_tab.dart`'s equivalent
/// cards which predate this file and were left as-is.
class _PerformanceCard extends StatelessWidget {
  const _PerformanceCard({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border.all(color: tokens.border),
        borderRadius: AppRadius.cardShape,
        boxShadow: tokens.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.text.labelSmall),
          AppSpacing.gapMd,
          child,
        ],
      ),
    );
  }
}

class _EquityCurveCard extends StatelessWidget {
  const _EquityCurveCard({required this.history});

  final EquityHistory history;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return _PerformanceCard(
      label: 'EQUITY CURVE',
      child: history.values.length < 2
          ? Text('Not enough readings yet this session.', style: context.text.bodySmall)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GradientLineChart(values: history.values, color: tokens.pnl(history.change ?? 0), height: 96),
                const SizedBox(height: 4),
                Text('This session only — not stored between launches.', style: context.text.labelSmall),
              ],
            ),
    );
  }
}

/// Wins, exits by reason, and total banked across [GridCycle]s the EA has
/// reported this session. Pure arithmetic, mirroring `_ActivityStats` above
/// -- small enough that a dedicated `lib/core/utils/` file would be one more
/// place to look for no shared behaviour.
class _GridCycleStats {
  const _GridCycleStats({
    required this.total,
    required this.wins,
    required this.targetExits,
    required this.trailExits,
    required this.totalBanked,
  });

  factory _GridCycleStats.from(List<GridCycle> cycles) {
    var wins = 0;
    var targetExits = 0;
    var trailExits = 0;
    var banked = 0.0;
    for (final cycle in cycles) {
      if (cycle.realizedProfit > 0) wins++;
      switch (cycle.reason) {
        case GridCycleReason.target:
          targetExits++;
        case GridCycleReason.trail:
          trailExits++;
      }
      banked += cycle.realizedProfit;
    }
    return _GridCycleStats(
      total: cycles.length,
      wins: wins,
      targetExits: targetExits,
      trailExits: trailExits,
      totalBanked: banked,
    );
  }

  final int total;
  final int wins;
  final int targetExits;
  final int trailExits;
  final double totalBanked;

  /// A win is a cycle that banked a positive combined P&L -- the same
  /// `realizedProfit > 0` reading `RecentActivityPanel`'s grid-cycle row
  /// already colours by. Null with no cycles: a 0% win rate and "no data
  /// yet" must not look the same.
  double? get winRatePercent => total == 0 ? null : (wins / total) * 100;
}

class _GridCycleRingCard extends StatelessWidget {
  const _GridCycleRingCard({required this.cycles});

  final List<GridCycle> cycles;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final stats = _GridCycleStats.from(cycles);
    final winRate = stats.winRatePercent;
    final ringColor = winRate == null ? tokens.textSecondary : (winRate >= 50 ? tokens.positive : tokens.negative);

    return _PerformanceCard(
      label: 'GRID CYCLE WIN RATE',
      child: stats.total == 0
          ? Text('No grid cycles banked yet this session.', style: context.text.bodySmall)
          : Row(
              children: [
                RingProgressChart(
                  size: 120,
                  stroke: 10,
                  rings: [
                    RingSpec(value: stats.wins.toDouble(), max: stats.total.toDouble(), color: ringColor, label: 'Win rate'),
                  ],
                  center: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${winRate!.toStringAsFixed(0)}%',
                        style: context.text.titleLarge?.copyWith(fontFeatures: AppTypography.numericFeatures),
                      ),
                      Text('${stats.total} cycles', style: context.text.labelSmall),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _StatRow(label: 'TARGET EXITS', value: '${stats.targetExits}'),
                      AppSpacing.gapMd,
                      _StatRow(label: 'GIVE-BACK EXITS', value: '${stats.trailExits}'),
                      AppSpacing.gapMd,
                      _StatRow(
                        label: 'TOTAL BANKED',
                        value: stats.totalBanked.toStringAsFixed(2),
                        color: tokens.pnl(stats.totalBanked),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.label, required this.value, this.color});

  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.labelSmall),
        Text(value, style: context.text.titleSmall?.copyWith(color: color, fontFeatures: AppTypography.numericFeatures)),
      ],
    );
  }
}

/// Floating P&L per symbol, summed across every currently open position
/// (managed and unmanaged alike, matching `_ExposureCard`'s scope on the
/// Dashboard). **Not a realized win/loss record**: `TRADE_UPDATE` carries no
/// `symbol` field (`trade_update.dart`), so there is no wire-reported way to
/// tie a closed trade back to a symbol without either a wire change (out of
/// scope for Phases 8-15) or a new orderId-to-symbol cache the size of this
/// feature does not justify. This reads live `BASKET_STATUS` positions
/// instead -- "which symbols are working for me right now" rather than a
/// historical ledger, honestly labelled as such.
class _SymbolPerformanceCard extends StatelessWidget {
  const _SymbolPerformanceCard({required this.positions});

  final List<BasketPosition> positions;

  @override
  Widget build(BuildContext context) {
    final bySymbol = <String, double>{};
    for (final position in positions) {
      bySymbol.update(position.symbol, (pnl) => pnl + position.floatingPnl, ifAbsent: () => position.floatingPnl);
    }
    final entries = bySymbol.entries.toList();

    return _PerformanceCard(
      label: 'PER-SYMBOL PERFORMANCE',
      child: entries.isEmpty
          ? Text('Nothing open on any symbol.', style: context.text.bodySmall)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedBarChart(
                  // Proportioned by the size of the swing either way; signed
                  // by the trailing figure, same split `_ExposureCard` uses
                  // between what proportions the bar and what the legend
                  // states.
                  segments: [for (final e in entries) (label: e.key, value: e.value.abs())],
                  // Summed over the segment's own sources rather than matched
                  // on its label, so the folded "Other" bucket states a net
                  // figure instead of rendering blank. Legs inside it can
                  // cancel -- that is the honest net, and the bar beside it
                  // still shows the gross swing.
                  trailingOf: (segment) {
                    final pnl = entries
                        .where((e) => segment.sources.contains(e.key))
                        .fold<double>(0, (sum, e) => sum + e.value);
                    return pnl.toStringAsFixed(2);
                  },
                ),
                const SizedBox(height: 4),
                Text('Floating P/L by symbol, currently open positions only.', style: context.text.labelSmall),
              ],
            ),
    );
  }
}

class _RegimeTimelineCard extends StatelessWidget {
  const _RegimeTimelineCard({required this.history});

  final RegimeHistory history;

  @override
  Widget build(BuildContext context) {
    return _PerformanceCard(label: 'REGIME TIMELINE', child: RegimeTimelineBar(history: history));
  }
}

