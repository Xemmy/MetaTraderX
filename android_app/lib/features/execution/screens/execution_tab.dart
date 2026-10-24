import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/feature_flags_providers.dart';
import '../../../widgets/exp/exp_tab_headers.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/max_lot_ladder_form.dart';
import '../../dashboard/widgets/strategy_x_grid_form.dart';
import '../../dashboard/widgets/strategy_n_night_scalp_form.dart';
import '../../dashboard/widgets/strategy_s_swing_form.dart';
import '../../dashboard/widgets/strategy_z_vwap_form.dart';
import 'command_bar_screen.dart';

/// How the trader is opening this position. The **first** decision on the
/// screen, and the one that decides what the rest of it looks like.
///
/// This used to be implicit and hidden: the manual ticket was the whole tab,
/// and the two strategy deploys lived as full-height sheets behind buttons
/// inside a collapsed "Advanced Parameters" panel. That meant the screen had
/// two entirely separate ways to open a position, one of them two taps deep
/// under a heading that gave no hint it was there.
/// The labels are the app's canonical trader-facing names for these
/// strategies, and the only names any screen shows: the EA's internal
/// "Strategy X" / "Strategy Z" letter codes stay on the wire
/// (DEPLOY_STRATEGY_X, DEPLOY_STRATEGY_Z_VWAP) and in the MQL5 sources,
/// but a trader never reads them. See `core/utils/wire_labels.dart` for the
/// same wire-token-vs-display-text split applied to ACKs and guard codes.
///
/// [vwapFade] was labelled "Scalping" until it collided with the "Scalp Grid
/// preset" button inside [grid]'s own form -- two unrelated features sharing
/// one word. It is named for what it does instead.
enum DeployMode {
  manual('Manual'),
  grid('Grid'),
  vwapFade('VWAP Fade'),
  nightScalp('Night Scalp'),
  swing('Swing'),
  maxLot('Max Lot');

  const DeployMode(this.label);

  final String label;
}

/// Execution tab: one linear decision, top to bottom -- **strategy, then
/// direction, then quick-fill, then the essentials**, with everything
/// optional folded under Advanced.
///
/// A slim top badge shows how much of the hard account drawdown ceiling is
/// still available (the Smart Strategy Recommendation Engine's
/// REGIME_SNAPSHOT reading), refreshed on every symbol change or its own
/// tap-to-refresh icon.
///
/// Below it, the [DeployMode] selector picks between the manual ticket and
/// the two strategy deploys, each independently hidden when its own Settings
/// flag (showStrategyXMode/showStrategyZVwapMode) is off, per the Dynamic
/// Visibility Engine. Selecting one swaps the body in place rather than
/// opening a sheet -- so there is exactly one place a trade starts, and it is
/// the first thing on screen.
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

  DeployMode _mode = DeployMode.manual;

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
    final showNightScalp = ref.watch(featureFlagsProvider.select((f) => f.showNightScalpMode));
    final showSwing = ref.watch(featureFlagsProvider.select((f) => f.showSwingMode));
    final showMaxLot = ref.watch(featureFlagsProvider.select((f) => f.showMaxLotMode));

    // Covers both "the EA's symbol just arrived/changed" and "the
    // connection came back after a drop" -- either way the request is
    // idempotent per symbol.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncRecommendationRequest());

    final modes = <DeployMode>[
      DeployMode.manual,
      if (showStrategyX) DeployMode.grid,
      if (showStrategyZVwap) DeployMode.vwapFade,
      if (showNightScalp) DeployMode.nightScalp,
      if (showSwing) DeployMode.swing,
      if (showMaxLot) DeployMode.maxLot,
    ];

    // A flag turned off while its mode was selected would otherwise strand
    // the tab on a body the trader can no longer reach any other way.
    final mode = modes.contains(_mode) ? _mode : DeployMode.manual;

    return Column(
      children: [
        // The big stat card is skipped on the Manual ticket: it costs a
        // third of a phone screen and pushes Stop Loss and the submit button
        // toward the fold. The drawdown badge below still carries the
        // headroom figure.
        if (mode != DeployMode.manual) const ExpTabHeader(ExpTab.execution, padding: EdgeInsets.fromLTRB(12, 12, 12, 0)),
        const _DrawdownBadgeRow(),
        // With only one mode available there is no choice to present, and a
        // one-segment control would be pure chrome.
        if (modes.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            // Up to five segments with both standing strategies enabled --
            // too many for a phone's width, so the row scrolls sideways
            // rather than truncating labels.
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SegmentedButton<DeployMode>(
                segments: [
                  for (final m in modes) ButtonSegment(value: m, label: Text(m.label)),
                ],
                selected: {mode},
                showSelectedIcon: false,
                onSelectionChanged: (selection) => setState(() => _mode = selection.first),
              ),
            ),
          ),
        Expanded(
          child: switch (mode) {
            DeployMode.manual => const CommandBarScreen(),
            DeployMode.grid => const StrategyXGridForm(),
            DeployMode.vwapFade => const StrategyZVwapForm(),
            DeployMode.nightScalp => const StrategyNNightScalpForm(),
            DeployMode.swing => const StrategySSwingForm(),
            DeployMode.maxLot => const MaxLotLadderForm(),
          },
        ),
      ],
    );
  }
}

/// `[ Drawdown Left: 7.3% of 80% ]`, or a warning-styled `[ Kill-switch OFF
/// -- sizing uncapped ]` when the trader has disabled the EA's kill-switch
/// -- the only thing left of the old "Analyzing market conditions" card.
/// Its own [Consumer] so a fresh REGIME_SNAPSHOT reply only repaints this
/// one row, not the whole screen.
class _DrawdownBadgeRow extends ConsumerWidget {
  const _DrawdownBadgeRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recommendation = ref.watch(dashboardProvider.select((s) => s.strategyRecommendation));
    final symbol = ref.watch(dashboardProvider.select((s) => s.symbolInfo?.name));
    final ladderPausedKillSwitch = ref.watch(dashboardProvider.select((s) => s.killSwitchPausedByLadder));
    final theme = Theme.of(context);

    // A reading for a different symbol is stale by definition -- the trader
    // switched markets while it was in flight -- and must not be shown as
    // this market's drawdown headroom.
    final applies = recommendation != null &&
        symbol != null &&
        symbol.trim().isNotEmpty &&
        recommendation.symbol.trim().toUpperCase() == symbol.trim().toUpperCase();
    final disabled = applies && recommendation.risk.drawdownGuardDisabled;
    final ceilingKnown = applies && recommendation.risk.ceilingKnown;
    final remaining = ceilingKnown ? recommendation.risk.remainingDrawdownPercent : null;
    final maxDrawdown = ceilingKnown ? recommendation.risk.maxAccountDrawdownPercent : null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // A FULL Max Lot ladder holds the EA's equity kill-switch paused
          // until it closes (MaxLotLadder.mqh). Shown in place of the
          // drawdown reading, which protects nothing while that is so.
          if (ladderPausedKillSwitch)
            Container(
              key: const Key('killSwitchPausedByLadder'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                'Kill-switch paused by Max Lot ladder',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                  fontWeight: FontWeight.bold,
                ),
              ),
            )
          else
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: disabled ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              disabled
                  ? 'Kill-switch OFF -- sizing uncapped'
                  : remaining == null || maxDrawdown == null
                      ? 'Drawdown Left: -- %'
                      : 'Drawdown Left: ${remaining.toStringAsFixed(1)}% of ${maxDrawdown.toStringAsFixed(0)}%',
              style: theme.textTheme.labelMedium?.copyWith(
                color: disabled ? theme.colorScheme.onErrorContainer : null,
                fontWeight: disabled ? FontWeight.bold : null,
              ),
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
