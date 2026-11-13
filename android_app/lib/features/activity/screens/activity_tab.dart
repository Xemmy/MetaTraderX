import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/equity_history.dart';
import '../../../core/models/grid_cycle.dart';
import '../../../core/models/mtf_structure.dart';
import '../../../core/models/news_feed.dart';
import '../../../core/models/regime_history.dart';
import '../../../core/settings/alert_rules_repository.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/settings/watchlist_repository.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/session_trade_stats.dart';
import '../../../widgets/charts/gradient_line_chart.dart';
import '../../../widgets/charts/regime_timeline_bar.dart';
import '../../../widgets/charts/ring_progress_chart.dart';
import '../../../widgets/charts/segmented_bar_chart.dart';
import '../../../core/utils/display_labels.dart';
import '../../../widgets/collapsible_section_card.dart';
import '../../../widgets/view_memory.dart';
import '../../../widgets/exp/exp_tab_headers.dart';
import '../../../widgets/metric_tile.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/recent_activity_panel.dart';
import '../../main/state/selected_tab_provider.dart';
import '../providers/chart_trading_provider.dart';
import 'trade_history_screen.dart';
import '../state/news_feed_provider.dart';
import '../widgets/alerts_panel.dart';
import '../widgets/market_watch_panel.dart';
import '../widgets/news_panel.dart';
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
///
/// docs/ANALYTICS_PROGRESSIVE_DISCLOSURE_PLAN.md: every surface below is a
/// [CollapsibleSectionCard], all six collapsed on first build and reset to
/// collapsed on every fresh launch -- no persisted expand state, matching
/// `settings_tab.dart`. The tab-focus news fetch [NewsPanel] used to trigger
/// from its own `build` lives here instead: `ExpansionTile` never builds a
/// collapsed section's children, so a fetch triggered from inside News would
/// silently stop firing whenever that section is closed.
class ActivityTab extends ConsumerStatefulWidget {
  const ActivityTab({super.key});

  @override
  ConsumerState<ActivityTab> createState() => _ActivityTabState();
}

class _ActivityTabState extends ConsumerState<ActivityTab> {
  bool _requestedNewsOnce = false;

  @override
  Widget build(BuildContext context) {
    // Only the five fields this tab shows. Watching the whole dashboard
    // state rebuilt the tab on every tick, latency ping and news frame.
    final (tradeUpdates, gridCycles, equityHistory, regimeHistory, positions) = ref.watch(
      dashboardProvider.select(
        (s) => (s.recentTradeUpdates, s.recentGridCycles, s.equityHistory, s.regimeHistory, s.basketStatus?.positions),
      ),
    );
    final showLatency = ref.watch(featureFlagsProvider.select((f) => f.showNetworkLatency));
    final showStructureMap = ref.watch(featureFlagsProvider.select((f) => f.showStructureMap));
    final showAlerts = ref.watch(featureFlagsProvider.select((f) => f.showAlerts));
    final showNews = ref.watch(featureFlagsProvider.select((f) => f.showNews));
    final structure = ref.watch(mtfStructureProvider);
    final stats = SessionTradeStats.from(tradeUpdates);
    final symbols = ref.watch(watchlistProvider);
    final alertRules = ref.watch(alertRulesProvider);
    final newsFeed = ref.watch(newsFeedProvider);

    // Fetch on tab focus, same trigger NewsPanel used to own directly: the
    // PageView keeps every tab alive (main_screen.dart), so this widget is
    // built once for the app's lifetime -- a plain initState fetch would
    // only ever fire once, not "every time the trader opens Activity".
    // Never a widget-owned Timer; periodic refresh is the bridge's job
    // (news/newsPoller.ts).
    ref.listen<int>(selectedTabProvider, (previous, next) {
      if (next == kActivityTabIndex && showNews) _requestNews();
    });
    if (!_requestedNewsOnce && showNews) {
      _requestedNewsOnce = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _requestNews());
    }

    return SafeArea(
      // Resumes at the same scroll offset (and, through CollapsibleSectionCard,
      // with the same sections open) after a tab hop.
      child: RememberedScroll(
        id: 'analytics',
        builder: (context, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.all(16),
          children: [
            const ExpTabHeader(ExpTab.analytics),
            Card(
              child: ListTile(
                leading: const Icon(Icons.history),
                title: const Text('Trade history'),
                subtitle: const Text('Closed trades, win rate and P&L by symbol and day'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TradeHistoryScreen())),
              ),
            ),
            CollapsibleSectionCard(
              accent: context.tokens.brand,
              icon: Icons.candlestick_chart_outlined,
              title: 'Market Watch',
              subtitle: symbols.isEmpty ? 'No pairs yet' : countOf(symbols.length, 'pair'),
              children: const [MarketWatchPanel(embedded: true)],
            ),
            if (showAlerts)
              CollapsibleSectionCard(
                accent: AppColors.categoryPurple,
                icon: Icons.notifications_active_outlined,
                title: 'Alerts',
                subtitle: alertRules.isEmpty ? 'No alerts set' : '${countOf(alertRules.length, 'rule')} armed',
                children: const [AlertsPanel(embedded: true)],
              ),
            if (showStructureMap)
              CollapsibleSectionCard(
                accent: AppColors.categoryBlueGrey,
                icon: Icons.account_tree_outlined,
                title: 'Structure Map',
                subtitle: _structureSummary(structure),
                children: [StructureMapCard(structure: structure, embedded: true)],
              ),
            if (showNews)
              CollapsibleSectionCard(
                accent: AppColors.categoryIndigo,
                icon: Icons.newspaper_outlined,
                title: 'News',
                subtitle: _newsSubtitle(newsFeed),
                children: const [NewsPanel(embedded: true)],
              ),
            CollapsibleSectionCard(
              accent: AppColors.categoryBlue,
              icon: Icons.insights_outlined,
              title: 'Performance',
              subtitle: _performanceSubtitle(stats),
              children: [
                _StatsGrid(stats: stats, showLatency: showLatency),
                const SizedBox(height: 12),
                _PerformanceSection(
                  equityHistory: equityHistory,
                  gridCycles: gridCycles,
                  positions: positions ?? const [],
                  regimeHistory: regimeHistory,
                ),
              ],
            ),
            CollapsibleSectionCard(
              accent: context.tokens.positive,
              icon: Icons.receipt_long_outlined,
              title: 'Execution Log',
              subtitle: _executionLogSubtitle(tradeUpdates.length + gridCycles.length),
              children: [
                RecentActivityPanel(updates: tradeUpdates, gridCycles: gridCycles),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _requestNews() {
    final accountId = ref.read(dashboardProvider).selectedAccountId;
    ref.read(newsFeedProvider.notifier).requestNews(accountId: accountId);
  }
}

/// Mirrors the summary line `StructureMapCard` renders itself in its
/// non-embedded form -- promoted here to the section header's subtitle since
/// the embedded card drops it.
String _structureSummary(MtfStructureMap? map) {
  if (map == null) return 'Waiting for the first reading from the EA';
  return '${map.macroTf} ${map.macroBias.label} · '
      '${map.swingTf} ${map.swingBias.label} · '
      '${map.entryTf} ${map.entryBias.label}'
      '${map.isStale ? ' · stale' : ''}';
}

String _newsSubtitle(NewsFeed feed) {
  if (!feed.available) return 'Not configured';
  final count = feed.events.length + feed.headlines.length;
  return count == 0 ? 'No news yet' : '${countOf(count, 'event')} today';
}

String _performanceSubtitle(SessionTradeStats stats) {
  if (!stats.hasClosedTrades) return 'No closed trades yet';
  final sign = stats.realizedPnl > 0 ? '+' : '';
  final winRate = stats.winRatePercent == null ? '--' : '${stats.winRatePercent!.toStringAsFixed(0)}%';
  return '$sign${stats.realizedPnl.toStringAsFixed(2)} realized · $winRate win rate';
}

String _executionLogSubtitle(int count) {
  return count == 0 ? 'No trade activity yet' : countOf(count, 'event');
}

class _StatsGrid extends StatelessWidget {
  const _StatsGrid({required this.stats, required this.showLatency});

  final SessionTradeStats stats;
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
  const _PerformanceSection({
    required this.equityHistory,
    required this.gridCycles,
    required this.positions,
    required this.regimeHistory,
  });

  final EquityHistory equityHistory;
  final List<GridCycle> gridCycles;
  final List<BasketPosition> positions;
  final RegimeHistory regimeHistory;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _EquityCurveCard(history: equityHistory),
        const SizedBox(height: 12),
        _GridCycleRingCard(cycles: gridCycles),
        const SizedBox(height: 12),
        _SymbolPerformanceCard(positions: positions),
        const SizedBox(height: 12),
        _RegimeTimelineCard(history: regimeHistory),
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
        borderRadius: context.shape.cardRadius,
        boxShadow: tokens.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.sectionLabel),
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
                GradientLineChart(drawInKey: 'analytics-equity', values: history.values, color: tokens.pnl(history.change ?? 0), height: 96),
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
                      Text(countOf(stats.total, 'cycle'), style: context.text.labelSmall),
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

