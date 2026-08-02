import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/feature_flags_providers.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/strategy_x_grid_form.dart';
import '../../dashboard/widgets/strategy_z_vwap_form.dart';
import 'command_bar_screen.dart';

/// Execution tab (CLAUDE.md Phase 1): a single, unified Command Bar
/// execution ticket -- no sub-tabs (Command Bar / Market Order / Strategy X
/// Grid / Scalping used to live here as a TabBar) and no scrolling
/// "Analyzing market conditions" card above it. In their place, a slim top
/// badge shows how much of the 10% hard account drawdown ceiling is still
/// available (the Smart Strategy Recommendation Engine's REGIME_SNAPSHOT
/// reading), refreshed on every symbol change or its own tap-to-refresh
/// icon.
///
/// Strategy X Grid / Scalping (Strategy Z VWAP) deploys -- each
/// independently hidden when its own Settings tab flag
/// (showStrategyXMode/showStrategyZVwapMode) is off, per the Dynamic
/// Visibility Engine -- stay reachable as full-height sheets opened from the
/// Command Bar's Advanced Parameters panel, rather than living on their own
/// tab.
class ExecutionTab extends ConsumerStatefulWidget {
  const ExecutionTab({super.key});

  @override
  ConsumerState<ExecutionTab> createState() => _ExecutionTabState();
}

class _ExecutionTabState extends ConsumerState<ExecutionTab> {
  /// The symbol the in-flight/most recent GET_REGIME_SNAPSHOT was for.
  /// Tracked so a symbol change re-requests exactly once, rather than on
  /// every rebuild. A dropped connection leaves this unset, so the next
  /// rebuild after reconnect retries on its own.
  String? _requestedSymbol;

  @override
  void initState() {
    super.initState();
    // The first request has to wait for the frame: the WebSocket connection
    // (and the account the request is routed to) is resolved through
    // providers that aren't safe to read during initState.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncRecommendationRequest());
  }

  /// The market being analyzed: the EA's own attached chart symbol, which is
  /// the only symbol the bridge has a regime reading for (see
  /// MarketRegimePayload).
  String? get _activeSymbol => ref.read(dashboardProvider).symbolInfo?.name;

  void _syncRecommendationRequest() {
    if (!mounted) return;
    final symbol = _activeSymbol;
    if (symbol == null || symbol.trim().isEmpty) return;
    if (_requestedSymbol == symbol) return;

    final sent = ref.read(dashboardProvider.notifier).requestRegimeSnapshot(symbol);
    if (!sent) return;
    setState(() => _requestedSymbol = symbol);
  }

  @override
  Widget build(BuildContext context) {
    final showStrategyX = ref.watch(featureFlagsProvider.select((f) => f.showStrategyXMode));
    final showStrategyZVwap = ref.watch(featureFlagsProvider.select((f) => f.showStrategyZVwapMode));

    // Covers both "the EA's symbol just arrived/changed" and "the
    // connection came back after a drop" -- either way the request is
    // idempotent per symbol.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncRecommendationRequest());

    return Column(
      children: [
        const _DrawdownBadgeRow(),
        Expanded(
          child: CommandBarScreen(
            onOpenGridTab: showStrategyX ? () => _openStrategySheet(context, const StrategyXGridForm()) : null,
            onOpenScalpingTab: showStrategyZVwap ? () => _openStrategySheet(context, const StrategyZVwapForm()) : null,
          ),
        ),
      ],
    );
  }

  void _openStrategySheet(BuildContext context, Widget form) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => FractionallySizedBox(heightFactor: 0.92, child: form),
    );
  }
}

/// `[ Drawdown Left: 7.3% of 10% ]` -- the only thing left of the old
/// "Analyzing market conditions" card. Its own [Consumer] so a fresh
/// REGIME_SNAPSHOT reply only repaints this one row, not the whole screen.
class _DrawdownBadgeRow extends ConsumerWidget {
  const _DrawdownBadgeRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recommendation = ref.watch(dashboardProvider.select((s) => s.strategyRecommendation));
    final symbol = ref.watch(dashboardProvider.select((s) => s.symbolInfo?.name));
    final theme = Theme.of(context);

    // A reading for a different symbol is stale by definition -- the trader
    // switched markets while it was in flight -- and must not be shown as
    // this market's drawdown headroom.
    final applies = recommendation != null &&
        symbol != null &&
        symbol.trim().isNotEmpty &&
        recommendation.symbol.trim().toUpperCase() == symbol.trim().toUpperCase();
    final remaining = applies ? recommendation.risk.remainingDrawdownPercent : null;
    final maxDrawdown = applies ? recommendation.risk.maxAccountDrawdownPercent : 10.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              remaining == null
                  ? 'Drawdown Left: -- %'
                  : 'Drawdown Left: ${remaining.toStringAsFixed(1)}% of ${maxDrawdown.toStringAsFixed(0)}%',
              style: theme.textTheme.labelMedium,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh, size: 20),
            tooltip: 'Re-analyze market',
            onPressed: () {
              final active = symbol;
              if (active != null && active.trim().isNotEmpty) {
                ref.read(dashboardProvider.notifier).requestRegimeSnapshot(active);
              }
            },
          ),
        ],
      ),
    );
  }
}
