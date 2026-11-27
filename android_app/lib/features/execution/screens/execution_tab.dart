import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/feature_flags_providers.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/max_lot_ladder_form.dart';
import '../../dashboard/widgets/strategy_x_grid_form.dart';
import '../../dashboard/widgets/strategy_n_night_scalp_form.dart';
import '../../dashboard/widgets/strategy_s_swing_form.dart';
import '../../dashboard/widgets/strategy_z_vwap_form.dart';
import '../../zones/screens/trade_zones_panel.dart';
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
  maxLot('Max Lot'),
  zones('Zones');

  const DeployMode(this.label);

  final String label;
}

/// A request to open the Execution tab in a particular mode, set by something
/// elsewhere that cannot reach this tab's private state (the Dashboard's zone
/// strip). The tab applies it and clears it. Null = nothing requested.
final requestedDeployModeProvider = StateProvider<DeployMode?>((ref) => null);

/// Execution tab: one linear decision, top to bottom -- **strategy, then
/// direction, then quick-fill, then the essentials**, with everything
/// optional folded under Advanced.
///
/// A REGIME_SNAPSHOT is still requested on every symbol change (the
/// dashboard and assistant read it), but the top of this tab only shows a
/// badge when the EA's kill-switch is off or paused.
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

class _ExecutionTabState extends ConsumerState<ExecutionTab> with AutomaticKeepAliveClientMixin {
  /// The shell's PageView disposes every page it is not showing, which used
  /// to throw away the ticket -- side, SL/TP, size, the order status strip --
  /// whenever the trader glanced at Positions.
  ///
  /// The manual ticket is therefore kept alive while it is the mode on
  /// screen. That is cheap: it rebuilds only its small tick-watching pieces
  /// (see CommandBarScreen's battery note), and its symbol simply keeps
  /// streaming, so coming back shows a live price instead of "Fetching
  /// price...". The strategy forms are not: each watches the whole dashboard
  /// state, and kept alive off screen they would rebuild on every tick. They
  /// keep their mode (see [_modeMemoId]) but start fresh, as before.
  @override
  bool get wantKeepAlive => _mode == DeployMode.manual;

  /// The chosen [DeployMode], kept in the route's PageStorage so a hop to
  /// another tab comes back to the same mode even when this tab was not kept
  /// alive. Session-only.
  static const _modeMemoId = 'execution-deploy-mode';
  PageStorageBucket? _modeBucket;
  bool _modeRestored = false;

  /// The symbol the in-flight/most recent GET_REGIME_SNAPSHOT was for.
  /// Tracked so a symbol change re-requests exactly once, rather than on
  /// every rebuild. A dropped connection leaves this unset, so the next
  /// rebuild after reconnect retries on its own.
  String? _requestedSymbol;

  DeployMode _mode = DeployMode.manual;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _modeBucket = PageStorage.maybeOf(context);
    if (_modeRestored) return;
    _modeRestored = true;
    // Read before the first build, so wantKeepAlive is right from the start.
    final saved = _modeBucket?.readState(context, identifier: _modeMemoId);
    if (saved is DeployMode) _mode = saved;
  }

  void _selectMode(DeployMode mode) {
    setState(() => _mode = mode);
    _modeBucket?.writeState(context, mode, identifier: _modeMemoId);
    updateKeepAlive();
  }

  @override
  void initState() {
    super.initState();
    // The first request has to wait for the frame: the WebSocket connection
    // (and the account the request is routed to) is resolved through
    // providers that aren't safe to read during initState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncRecommendationRequest();
      _applyRequestedMode(ref.read(requestedDeployModeProvider));
    });
  }

  /// Applies a mode asked for from elsewhere, then clears the request so it
  /// fires once. Covers a request made before this tab was ever built; the
  /// `ref.listen` in [build] covers one made while it is.
  void _applyRequestedMode(DeployMode? requested) {
    if (!mounted || requested == null) return;
    ref.read(requestedDeployModeProvider.notifier).state = null;
    _selectMode(requested);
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
    super.build(context);
    ref.listen<DeployMode?>(requestedDeployModeProvider, (previous, next) => _applyRequestedMode(next));
    final showStrategyX = ref.watch(featureFlagsProvider.select((f) => f.showStrategyXMode));
    final showStrategyZVwap = ref.watch(featureFlagsProvider.select((f) => f.showStrategyZVwapMode));
    final showNightScalp = ref.watch(featureFlagsProvider.select((f) => f.showNightScalpMode));
    final showSwing = ref.watch(featureFlagsProvider.select((f) => f.showSwingMode));
    final showMaxLot = ref.watch(featureFlagsProvider.select((f) => f.showMaxLotMode));
    final showZones = ref.watch(featureFlagsProvider.select((f) => f.showTradeZonesMode));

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
      if (showZones) DeployMode.zones,
    ];

    // A flag turned off while its mode was selected would otherwise strand
    // the tab on a body the trader can no longer reach any other way.
    final mode = modes.contains(_mode) ? _mode : DeployMode.manual;

    return Column(
      children: [
        // No hero stat card in any mode: it cost a third of a phone screen
        // and only some modes showed it. Only kill-switch warnings remain.
        const _DrawdownBadgeRow(),
        // With only one mode available there is no choice to present, and a
        // one-segment control would be pure chrome.
        if (modes.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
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
                onSelectionChanged: (selection) => _selectMode(selection.first),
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
            DeployMode.zones => const TradeZonesPanel(),
          },
        ),
      ],
    );
  }
}

/// Safety warnings only: a warning-styled `[ Kill-switch OFF -- sizing
/// uncapped ]` when the trader has disabled the EA's kill-switch, or
/// `[ Kill-switch paused by Max Lot ladder ]` while a FULL ladder holds it
/// paused. The routine "Drawdown Left: x% of y%" pill and its refresh icon
/// are gone -- they cost a row on every mode for a figure that only matters
/// when something is wrong. With nothing to warn about this renders nothing.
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
    // switched markets while it was in flight.
    final applies = recommendation != null &&
        symbol != null &&
        symbol.trim().isNotEmpty &&
        recommendation.symbol.trim().toUpperCase() == symbol.trim().toUpperCase();
    final disabled = applies && recommendation.risk.drawdownGuardDisabled;

    // A FULL Max Lot ladder holds the EA's equity kill-switch paused until it
    // closes (MaxLotLadder.mqh) -- that takes precedence over the OFF reading.
    final String? warning = ladderPausedKillSwitch
        ? 'Kill-switch paused by Max Lot ladder'
        : disabled
            ? 'Kill-switch OFF -- sizing uncapped'
            : null;
    if (warning == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          key: ladderPausedKillSwitch ? const Key('killSwitchPausedByLadder') : const Key('killSwitchOff'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: theme.colorScheme.errorContainer,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            warning,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onErrorContainer,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }
}
