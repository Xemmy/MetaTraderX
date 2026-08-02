import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/models/strategy_recommendation.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/order_validation.dart';
import '../../../core/utils/price_points_converter.dart';
import '../../../core/utils/risk_calculator.dart';
import '../../../core/utils/tranche_splitter.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_notifier.dart';
import '../../dashboard/state/dashboard_state.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import '../../dashboard/widgets/market_preview.dart';
import '../../dashboard/widgets/price_points_calculator.dart';
import '../../dashboard/widgets/quick_offset_chips.dart';
import '../../dashboard/widgets/risk_preset_selector.dart';
import '../../dashboard/widgets/strategy_x_grid_form.dart';
import '../../dashboard/widgets/strategy_z_vwap_form.dart';
import '../widgets/recommendation_card.dart';
import 'command_bar_screen.dart';

/// Common quick-set pip distances offered under the Stop Loss/Take Profit
/// fields whenever a live tick is available for the typed symbol.
const _quickOffsetPresets = [20.0, 50.0, 100.0, 200.0];

typedef _OrderBreakdown = ({double cashAtRisk, double lotSize, bool isBelowMinimum, TrancheBreakdown tranches});

/// How the trader is entering the stop-loss/take-profit: as a distance in
/// pips from the live price, or as an exact price level. Pips mode
/// needs a live tick for the typed symbol -- there is none for anything
/// other than the EA's own attached chart symbol, so entry falls back to
/// exact-price mode whenever the typed symbol doesn't match.
enum _DistanceMode { pips, price }

/// Execution tab (CLAUDE.md Phase 1): Symbol Selector, live Bid/Ask,
/// Market Order / Strategy X Grid / Scalping (Strategy Z VWAP) tabs -- the
/// latter two each independently hidden when their own Settings tab flag
/// (showStrategyXMode/showStrategyZVwapMode) is off, collapsing to a bare
/// Market Order screen if both are off (Phase 2 Dynamic Visibility Engine)
/// -- the dynamic Risk Slider, and the persistent Order Summary Card
/// anchored above the execution button.
///
/// This is also the ecosystem's strategy deployment screen, so the Smart
/// Strategy Recommendation Engine lives here: on open (and on every symbol
/// change) it asks the bridge for a pre-trade market read via
/// GET_REGIME_SNAPSHOT, renders the answer as a [RecommendationCard] above
/// the tabs, and mirrors that verdict onto the tabs themselves -- the Grid
/// tab is flagged as recommended in a Ranging market and carries an orange
/// warning border in a Trending one, where the Market Order tab (the manual
/// pullback entry path) is flagged instead.
///
/// The verdict never gates anything: both tabs stay fully usable, and the
/// card's override clears the warning styling for a trader who wants a grid
/// anyway -- typically a Dormant/Pending one placed clear of current price.
class ExecutionTab extends ConsumerStatefulWidget {
  const ExecutionTab({super.key});

  @override
  ConsumerState<ExecutionTab> createState() => _ExecutionTabState();
}

class _ExecutionTabState extends ConsumerState<ExecutionTab> with TickerProviderStateMixin {
  static const int _marketOrderTabIndex = 1;

  // Command Bar and Market Order are always present; Grid/Scalping tabs are
  // each independently gated by a Dynamic Visibility Engine flag
  // (showStrategyXMode/showStrategyZVwapMode), so the tab count -- and which
  // index is which beyond the first two -- varies at runtime;
  // _ensureTabController recreates the controller whenever that count
  // changes (flags only ever change on the Settings tab, so this is a rare
  // rebuild, not a per-frame one).
  late TabController _tabController;
  int _tabControllerLength = 0;

  /// The symbol the in-flight/most recent GET_REGIME_SNAPSHOT was for.
  /// Tracked so a symbol change re-requests exactly once, rather than on
  /// every rebuild.
  String? _requestedSymbol;

  /// Set when the trader explicitly dismisses a "don't grid a trend"
  /// warning. Reset on every fresh symbol so an override never silently
  /// carries over to a different market.
  bool _overrideRecommendation = false;

  @override
  void initState() {
    super.initState();
    _tabControllerLength = 2;
    _tabController = TabController(length: _tabControllerLength, vsync: this);
    // The first request has to wait for the frame: the WebSocket connection
    // (and the account the request is routed to) is resolved through
    // providers that aren't safe to read during initState.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncRecommendationRequest());
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  /// Recreates the tab controller when the number of visible tabs changes
  /// (a Grid/Scalping flag was toggled on the Settings tab) -- TabBar/
  /// TabBarView both require a controller whose length matches exactly.
  void _ensureTabController(int length) {
    if (length == _tabControllerLength) return;
    final oldController = _tabController;
    _tabControllerLength = length;
    _tabController = TabController(length: length, vsync: this);
    // Deferred: disposing the old controller synchronously here can run
    // mid-build (this is called from build()), which TabController's own
    // listeners don't tolerate cleanly.
    WidgetsBinding.instance.addPostFrameCallback((_) => oldController.dispose());
  }

  /// The market being deployed into: the EA's own attached chart symbol,
  /// which is the only symbol the bridge has a regime reading for (see
  /// MarketRegimePayload).
  String? get _activeSymbol => ref.read(dashboardProvider).symbolInfo?.name;

  /// Issues a GET_REGIME_SNAPSHOT when the active symbol has changed since
  /// the last one (or there hasn't been one yet). A dropped connection
  /// leaves `_requestedSymbol` unset, so the next rebuild after reconnect
  /// retries on its own.
  void _syncRecommendationRequest() {
    if (!mounted) return;
    final symbol = _activeSymbol;
    if (symbol == null || symbol.trim().isEmpty) return;
    if (_requestedSymbol == symbol) return;

    final sent = ref.read(dashboardProvider.notifier).requestRegimeSnapshot(symbol);
    if (!sent) return;
    setState(() {
      _requestedSymbol = symbol;
      _overrideRecommendation = false;
    });
  }

  /// Explicit re-analyze (the card's refresh button): unlike
  /// [_syncRecommendationRequest] this always goes out, since the trader is
  /// asking for a fresh reading of the same symbol.
  void _refreshRecommendation() {
    final symbol = _activeSymbol;
    if (symbol == null || symbol.trim().isEmpty) return;
    ref.read(dashboardProvider.notifier).requestRegimeSnapshot(symbol);
  }

  @override
  Widget build(BuildContext context) {
    final showStrategyX = ref.watch(featureFlagsProvider.select((f) => f.showStrategyXMode));
    final showStrategyZVwap = ref.watch(featureFlagsProvider.select((f) => f.showStrategyZVwapMode));
    final symbol = ref.watch(dashboardProvider.select((s) => s.symbolInfo?.name));
    final recommendation = ref.watch(dashboardProvider.select((s) => s.strategyRecommendation));

    // Covers both "the EA's symbol just arrived/changed" and "the
    // connection came back after a drop" -- either way the request is
    // idempotent per symbol.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncRecommendationRequest());

    // Command Bar (index 0) and Market Order (index 1) are always present;
    // each strategy tab beyond them is independently gated by its own
    // Dynamic Visibility Engine flag, so its index shifts depending on
    // which of the others are also on.
    int nextIndex = 2;
    final gridTabIndex = showStrategyX ? nextIndex++ : null;
    final scalpingTabIndex = showStrategyZVwap ? nextIndex++ : null;
    final tabCount = nextIndex;
    _ensureTabController(tabCount);

    final card = RecommendationCard(
      recommendation: recommendation,
      symbol: symbol,
      overridden: _overrideRecommendation,
      showStrategyTabs: showStrategyX,
      onOverride: () => setState(() => _overrideRecommendation = true),
      onRestore: () => setState(() => _overrideRecommendation = false),
      onRefresh: _refreshRecommendation,
      onOpenGridTab: gridTabIndex == null ? () {} : () => _tabController.animateTo(gridTabIndex),
      onOpenMarketOrderTab: () => _tabController.animateTo(_marketOrderTabIndex),
    );

    // A recommendation for a different symbol is ignored for tab styling
    // for the same reason the card ignores it -- it describes a market the
    // trader is no longer looking at.
    final applies = recommendation != null &&
        symbol != null &&
        recommendation.symbol.trim().toUpperCase() == symbol.trim().toUpperCase();
    final recommendsGrid = applies && recommendation.recommended == RecommendedStrategy.gridStrategyX;
    final warnsAgainstGrid = applies && recommendation.warnsAgainstGrid && !_overrideRecommendation;

    return Column(
      children: [
        card,
        Material(
          child: TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              const Tab(icon: Icon(Icons.bolt, size: 18), text: 'Command Bar'),
              _StrategyTab(
                label: 'Market Order',
                infoTitle: 'Market Order',
                infoExplanation:
                    'A single manual order with your own Stop Loss and Take '
                    'Profit. This is the direct entry path -- e.g. placing a '
                    'pullback by hand in a trending market, where a grid '
                    'strategy is not the right tool.',
                // In a trend the manual entry path is the recommended one:
                // this build has no automated pullback strategy, so a
                // pullback is placed here by hand.
                highlighted: warnsAgainstGrid,
                badge: warnsAgainstGrid ? 'Pullback' : null,
              ),
              if (showStrategyX)
                _StrategyTab(
                  label: 'Strategy X Grid',
                  infoTitle: 'Strategy X Grid',
                  infoExplanation:
                      'Deploys a price-range grid of multiple levels that '
                      'share one direction and one outer Stop Loss. Best '
                      'suited to a ranging market rather than a strong trend.',
                  highlighted: recommendsGrid,
                  warning: warnsAgainstGrid,
                  badge: recommendsGrid ? 'Recommended' : null,
                ),
              if (showStrategyZVwap)
                const _StrategyTab(
                  label: 'Scalping',
                  infoTitle: 'Scalping (Strategy Z VWAP)',
                  infoExplanation:
                      'Arms a standing watcher that fades sharp moves away '
                      "from the day's VWAP back toward it, evaluating every "
                      'closed candle until it fires or the EA restarts.',
                ),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              CommandBarScreen(
                onOpenGridTab: gridTabIndex == null ? null : () => _tabController.animateTo(gridTabIndex),
                onOpenScalpingTab: scalpingTabIndex == null ? null : () => _tabController.animateTo(scalpingTabIndex),
              ),
              const _MarketOrderTab(),
              if (showStrategyX) const StrategyXGridForm(),
              if (showStrategyZVwap) const StrategyZVwapForm(),
            ],
          ),
        ),
      ],
    );
  }
}

/// One deployment tab, decorated to mirror the recommendation card above
/// it: a coloured outline plus a small badge when this tab is the
/// recommended one, and an orange border + warning icon when it is the
/// discouraged one. Decoration only -- a warned tab is still selectable and
/// its form still submits.
class _StrategyTab extends StatelessWidget {
  const _StrategyTab({
    required this.label,
    required this.infoTitle,
    required this.infoExplanation,
    this.highlighted = false,
    this.warning = false,
    this.badge,
  });

  final String label;
  final String infoTitle;
  final String infoExplanation;
  final bool highlighted;
  final bool warning;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Color? outline = warning
        ? recommendationWarningColor
        : (highlighted ? theme.colorScheme.primary : null);

    return Tab(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: outline == null
            ? null
            : BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: outline, width: 1.5),
                color: outline.withValues(alpha: 0.08),
              ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (warning) ...[
              const Icon(Icons.warning_amber_rounded, size: 16, color: recommendationWarningColor),
              const SizedBox(width: 4),
            ],
            Text(label),
            const SizedBox(width: 2),
            FeatureInfoIcon(title: infoTitle, explanation: infoExplanation),
            if (badge != null) ...[
              const SizedBox(width: 4),
              Text(
                badge!,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: outline ?? theme.colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MarketOrderTab extends ConsumerStatefulWidget {
  const _MarketOrderTab();

  @override
  ConsumerState<_MarketOrderTab> createState() => _MarketOrderTabState();
}

class _MarketOrderTabState extends ConsumerState<_MarketOrderTab> {
  final _formKey = GlobalKey<FormState>();
  final _slController = TextEditingController();
  final _tpController = TextEditingController();
  final _commentController = TextEditingController();

  OrderSide _side = OrderSide.buy;
  _DistanceMode _mode = _DistanceMode.pips;
  late double _riskPercent;
  bool _broadcast = false;

  /// Broker spelling chosen in the symbol picker (Dynamic Symbol
  /// Synchronization). Seeded from the EA's own attached chart symbol, which
  /// is by definition a name this broker uses.
  String _symbol = '';
  String? _symbolError;
  String? _submitError;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final state = ref.read(dashboardProvider);
    _symbol = state.symbolInfo?.name ?? '';
    _riskPercent = state.riskPresetPercent;
    // Drives the Order Summary card's real-time recompute as the trader types.
    _slController.addListener(() => setState(() {}));
    // The first request has to wait for the frame, same reasoning as
    // _ExecutionTabState's own postFrameCallback pattern.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncSymbolSubscription());
  }

  /// The symbol the in-flight/most recent SUBSCRIBE_SYMBOLS (Multi-Symbol
  /// Price Streaming) was for -- tracked so a symbol change resubscribes
  /// exactly once. A failed send (no connection yet) leaves this unset, so
  /// the next rebuild retries on its own.
  String? _subscribedSymbol;

  /// Issues a SUBSCRIBE_SYMBOLS when this form's own typed/picked symbol
  /// ([_symbol]) has changed since the last one -- the whole point is live
  /// pricing for a symbol other than the one the EA's chart happens to be
  /// attached to.
  void _syncSymbolSubscription() {
    if (!mounted) return;
    final typed = _symbol.trim();
    if (typed.isEmpty || typed == _subscribedSymbol) return;
    final sent = ref.read(dashboardProvider.notifier).subscribeToSymbols([typed]);
    if (!sent) return;
    setState(() => _subscribedSymbol = typed);
  }

  @override
  void dispose() {
    _slController.dispose();
    _tpController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  /// Live tick/symbol specs for the typed symbol -- the EA's own attached
  /// chart symbol (always live) or, via Multi-Symbol Price Streaming, any
  /// symbol [_syncSymbolSubscription] has asked the EA to also watch. Null
  /// until the EA has reported both (SYMBOL_INFO/TICK for a just-picked
  /// symbol can trail the subscription by a beat, and for an unrecognized
  /// symbol never arrives at all).
  ({double bid, double ask, double pipSize, int digits})? _liveMarket() {
    final state = ref.read(dashboardProvider);
    final typed = _symbol.trim();
    if (typed.isEmpty) return null;
    final symbolInfo = state.symbolInfoForSymbol(typed);
    final tick = state.tickForSymbol(typed);
    if (symbolInfo == null || tick == null) return null;
    return (bid: tick.bid, ask: tick.ask, pipSize: symbolInfo.pipSize, digits: symbolInfo.digits);
  }

  /// Cash-at-risk, calculated lot size, and the tranche split for the
  /// current symbol/side/mode/risk/stop-loss inputs. Null whenever there
  /// isn't enough live data (no matching market/symbol specs, no balance
  /// yet) or the stop-loss field doesn't hold a usable value yet.
  _OrderBreakdown? _computeOrderBreakdown(
    DashboardState state,
    ({double bid, double ask, double pipSize, int digits})? market,
    double? stopLossPoints,
  ) {
    final balance = state.balance;
    final symbolInfo = state.symbolInfo;
    if (balance == null || balance <= 0 || market == null || symbolInfo == null) return null;
    if (stopLossPoints == null || stopLossPoints <= 0) return null;

    final RiskCalculationResult risk;
    try {
      risk = RiskCalculator.calculateLotSize(
        accountValue: balance,
        riskPercent: _riskPercent,
        stopLossPoints: stopLossPoints,
        tickValue: symbolInfo.tickValue,
        lotStep: symbolInfo.volumeStep,
        minLot: symbolInfo.volumeMin,
        maxLot: symbolInfo.volumeMax,
      );
    } catch (_) {
      return null;
    }

    final tranches = TrancheSplitter.split(
      totalLots: risk.lotSize,
      lotStep: symbolInfo.volumeStep,
      minLot: symbolInfo.volumeMin,
      labels: const ['Tranche A', 'Tranche B', 'Tranche C'],
    );

    return (
      cashAtRisk: balance * (_riskPercent / 100),
      lotSize: risk.lotSize,
      isBelowMinimum: risk.isBelowBrokerMinimum,
      tranches: tranches,
    );
  }

  /// Fills [controller] from a tapped quick-offset chip: in Pips mode
  /// that's just the raw pips value; in Price mode it's the absolute
  /// price that distance resolves to (same reference price/formula the
  /// actual submission uses -- [stopLossPriceFromPoints]/
  /// [takeProfitPriceFromPoints], fed a pip-sized `point` -- see
  /// SymbolInfo.pipSize), formatted to the symbol's own digits.
  void _applyQuickOffset(
    TextEditingController controller,
    double points,
    ({double bid, double ask, double pipSize, int digits}) market, {
    required bool isStopLoss,
  }) {
    if (_mode == _DistanceMode.pips) {
      controller.text = points.toStringAsFixed(points % 1 == 0 ? 0 : 1);
      return;
    }
    final price = isStopLoss
        ? stopLossPriceFromPoints(side: _side, points: points, point: market.pipSize, bid: market.bid, ask: market.ask)
        : takeProfitPriceFromPoints(side: _side, points: points, point: market.pipSize, bid: market.bid, ask: market.ask);
    controller.text = price.toStringAsFixed(market.digits);
  }

  /// The SL field holds a pips distance in Pips mode, or an absolute
  /// price in Price mode -- normalizes either to a pips distance from the
  /// side's reference price (ask for BUY, bid for SELL), matching the same
  /// reference the actual order submission uses.
  double? _resolveStopLossPoints(({double bid, double ask, double pipSize, int digits}) market) {
    final text = _slController.text.trim();
    if (text.isEmpty) return null;
    final parsed = double.tryParse(text);
    if (parsed == null || parsed <= 0) return null;
    if (_mode == _DistanceMode.pips) return parsed;

    final reference = _side == OrderSide.buy ? market.ask : market.bid;
    return pointsBetween(priceA: reference, priceB: parsed, point: market.pipSize);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final flags = ref.watch(featureFlagsProvider);
    final market = _liveMarket();
    final canUsePipsMode = market != null;
    final slPoints = market != null ? _resolveStopLossPoints(market) : null;
    final breakdown = _computeOrderBreakdown(state, market, slPoints);
    final lotDecimals = state.symbolInfo != null ? _decimalsForStep(state.symbolInfo!.volumeStep) : 2;
    final blockedByLotSize = breakdown?.isBelowMinimum ?? false;

    if (!canUsePipsMode && _mode == _DistanceMode.pips) {
      // Typed symbol has no live tick (or was just changed) -- fall back
      // automatically rather than leaving the trader stuck on a mode that
      // can't be computed.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _mode = _DistanceMode.price);
      });
    }

    return SafeArea(
      child: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (market != null) MarketPreview(bid: market.bid, ask: market.ask),
            if (market == null)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'No live price for this symbol -- enter an exact stop-loss/take-profit price.',
                  style: TextStyle(fontStyle: FontStyle.italic),
                ),
              ),
            SymbolSelectorWidget(
              selected: _symbol.isEmpty ? const [] : [_symbol],
              errorText: _symbolError,
              onSelectionChanged: (symbols) {
                setState(() {
                  _symbol = symbols.isEmpty ? '' : symbols.first;
                  _symbolError = null;
                });
                _syncSymbolSubscription();
              },
            ),
            const SizedBox(height: 16),
            SegmentedButton<OrderSide>(
              segments: const [
                ButtonSegment(value: OrderSide.buy, label: Text('BUY')),
                ButtonSegment(value: OrderSide.sell, label: Text('SELL')),
              ],
              selected: {_side},
              onSelectionChanged: (selection) => setState(() => _side = selection.first),
            ),
            const SizedBox(height: 16),
            if (canUsePipsMode)
              SegmentedButton<_DistanceMode>(
                segments: const [
                  ButtonSegment(value: _DistanceMode.pips, label: Text('Distance (pips)')),
                  ButtonSegment(value: _DistanceMode.price, label: Text('Exact price')),
                ],
                selected: {_mode},
                onSelectionChanged: (selection) => setState(() => _mode = selection.first),
              ),
            if (market != null && flags.showPricePointsCalc) ...[
              const SizedBox(height: 16),
              PricePointsCalculator(
                referencePrice: _side == OrderSide.buy ? market.ask : market.bid,
                pipSize: market.pipSize,
                digits: market.digits,
                referenceLabel: _side == OrderSide.buy ? 'Ask' : 'Bid',
              ),
            ],
            const SizedBox(height: 16),
            TextFormField(
              controller: _slController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: _mode == _DistanceMode.pips ? 'Stop loss (pips)' : 'Stop loss (price)',
              ),
              validator: (value) => _validateRequiredNumber(value, 'Stop loss'),
            ),
            if (market != null) ...[
              const SizedBox(height: 8),
              QuickOffsetChips(
                offsets: _quickOffsetPresets,
                onSelected: (points) => _applyQuickOffset(_slController, points, market, isStopLoss: true),
              ),
            ],
            const SizedBox(height: 12),
            TextFormField(
              controller: _tpController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: _mode == _DistanceMode.pips ? 'Take profit (pips, optional)' : 'Take profit (price, optional)',
              ),
              validator: (value) => value == null || value.trim().isEmpty ? null : _validateRequiredNumber(value, 'Take profit'),
            ),
            if (market != null) ...[
              const SizedBox(height: 8),
              QuickOffsetChips(
                offsets: _quickOffsetPresets,
                onSelected: (points) => _applyQuickOffset(_tpController, points, market, isStopLoss: false),
              ),
            ],
            const SizedBox(height: 16),
            Text('Risk preset', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            RiskPresetSelector(selectedPercent: _riskPercent, onChanged: (value) => setState(() => _riskPercent = value)),
            const SizedBox(height: 8),
            Text('Risk: ${_riskPercent.toStringAsFixed(1)}%', style: Theme.of(context).textTheme.titleMedium),
            Slider(
              value: _riskPercent,
              min: 0.1,
              max: 10,
              divisions: 99,
              label: '${_riskPercent.toStringAsFixed(1)}%',
              onChanged: (value) => setState(() => _riskPercent = value),
            ),
            if (flags.enableTradeCopierBroadcast) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Broadcast to all accounts (Trade Copier)'),
                subtitle: const Text('Sends this order to every connected MT5 terminal simultaneously.'),
                value: _broadcast,
                onChanged: (value) => setState(() => _broadcast = value),
              ),
            ],
            const SizedBox(height: 16),
            _buildOrderSummaryCard(
              state: state,
              breakdown: breakdown,
              slPoints: slPoints,
              lotDecimals: lotDecimals,
              showTrancheDetail: flags.showDetailedTranchePreview,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _commentController,
              decoration: const InputDecoration(labelText: 'Comment (optional)'),
            ),
            const SizedBox(height: 24),
            if (_submitError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_submitError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            FilledButton(
              onPressed: state.connectionStatus == WebSocketConnectionStatus.connected && !_submitting && !blockedByLotSize
                  ? () => _onSubmitPressed(context, notifier, market)
                  : null,
              child: Text(
                blockedByLotSize
                    ? 'Lot size below minimum'
                    : (state.connectionStatus == WebSocketConnectionStatus.connected ? 'Review Order' : 'Not connected'),
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  /// Order Summary card, placed directly above the Review Order/Execute
  /// button: surfaces the live inputs driving the calculation -- account
  /// balance, risk %, stop-loss (points), and the symbol's tick value --
  /// alongside the resulting cash-at-risk/lot-size/tranche breakdown. Backed
  /// by `ref.watch(dashboardProvider)` and the risk slider/SL field's own
  /// `setState` listeners, so it recomputes instantly as either changes.
  Widget _buildOrderSummaryCard({
    required DashboardState state,
    required _OrderBreakdown? breakdown,
    required double? slPoints,
    required int lotDecimals,
    required bool showTrancheDetail,
  }) {
    return _OrderSummaryCard(
      balance: state.balance,
      riskPercent: _riskPercent,
      slPoints: slPoints,
      tickValue: state.symbolInfo?.tickValue,
      breakdown: breakdown,
      lotDecimals: lotDecimals,
      showTrancheDetail: showTrancheDetail,
    );
  }

  String? _validateRequiredNumber(String? value, String label) {
    if (value == null || value.trim().isEmpty) return '$label is required';
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed <= 0) return '$label must be a positive number';
    return null;
  }

  Future<void> _onSubmitPressed(
    BuildContext context,
    DashboardNotifier notifier,
    ({double bid, double ask, double pipSize, int digits})? market,
  ) async {
    setState(() => _submitError = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;

    // Sent exactly as the terminal spells it (never uppercased): SymbolSelect
    // on the EA side is case-sensitive, so a broker's "XAUUSDm" must stay
    // "XAUUSDm". The picker hands back the Market Watch entry verbatim,
    // which is precisely why it replaced the old free-text field.
    final symbol = _symbol.trim();
    // The symbol picker isn't a FormField, so its "required" check lives
    // here rather than in the Form's validate() sweep above.
    if (symbol.isEmpty) {
      setState(() => _symbolError = 'Symbol is required');
      return;
    }
    final slInput = double.parse(_slController.text.trim());
    final tpText = _tpController.text.trim();
    final tpInput = tpText.isEmpty ? null : double.parse(tpText);

    double stopLossPrice;
    double? takeProfitPrice;

    if (_mode == _DistanceMode.pips && market != null) {
      stopLossPrice = stopLossPriceFromPoints(side: _side, points: slInput, point: market.pipSize, bid: market.bid, ask: market.ask);
      takeProfitPrice = tpInput == null
          ? null
          : takeProfitPriceFromPoints(side: _side, points: tpInput, point: market.pipSize, bid: market.bid, ask: market.ask);
    } else {
      stopLossPrice = slInput;
      takeProfitPrice = tpInput;
    }

    if (market != null) {
      final slError = validateStopLossPrice(side: _side, stopLossPrice: stopLossPrice, bid: market.bid, ask: market.ask);
      if (slError != null) {
        setState(() => _submitError = slError);
        return;
      }
      final tpError = validateTakeProfitPrice(side: _side, takeProfitPrice: takeProfitPrice, bid: market.bid, ask: market.ask);
      if (tpError != null) {
        setState(() => _submitError = tpError);
        return;
      }
    }

    final confirmed = await _showConfirmationDialog(
      context,
      symbol: symbol,
      side: _side,
      riskPercent: _riskPercent,
      stopLossPrice: stopLossPrice,
      takeProfitPrice: takeProfitPrice,
      broadcast: _broadcast,
    );
    if (confirmed != true || !context.mounted) return;

    setState(() => _submitting = true);
    final orderId = notifier.submitOrder(
      symbol: symbol,
      side: _side,
      volume: _riskPercent,
      stopLoss: stopLossPrice,
      takeProfit: takeProfitPrice,
      comment: _commentController.text.trim().isEmpty ? null : _commentController.text.trim(),
      broadcast: _broadcast,
      // The live price we observed at submit time -- lets the bridge's
      // max-slippage guard reject a stale order (CLAUDE.md Phase 6). Null
      // when there's no live tick yet, which just skips that guard.
      price: market == null ? null : (_side == OrderSide.buy ? market.ask : market.bid),
    );
    if (!context.mounted) return;
    setState(() => _submitting = false);

    if (orderId == null) {
      setState(() => _submitError = 'Order was not sent -- check the connection.');
      return;
    }
    _slController.clear();
    _tpController.clear();
    _commentController.clear();
  }

  Future<bool?> _showConfirmationDialog(
    BuildContext context, {
    required String symbol,
    required OrderSide side,
    required double riskPercent,
    required double stopLossPrice,
    required double? takeProfitPrice,
    required bool broadcast,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm order'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${side.wireValue} $symbol'),
            Text('Risk: ${riskPercent.toStringAsFixed(1)}%'),
            Text('Stop loss: ${stopLossPrice.toStringAsFixed(5)}'),
            Text('Take profit: ${takeProfitPrice == null ? '--' : takeProfitPrice.toStringAsFixed(5)}'),
            if (broadcast)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Broadcasting to ALL connected accounts (Trade Copier).',
                  style: TextStyle(color: Theme.of(dialogContext).colorScheme.error, fontWeight: FontWeight.bold),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Place Order')),
        ],
      ),
    );
  }
}

/// Decimal places implied by a lot step (e.g. 0.01 -> 2, 0.1 -> 1, 1.0 -> 0).
int _decimalsForStep(double step) {
  if (step <= 0) return 2;
  var text = step.toStringAsFixed(8);
  if (text.contains('.')) {
    text = text.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  final dot = text.indexOf('.');
  return dot < 0 ? 0 : text.length - dot - 1;
}

class _OrderSummaryCard extends StatelessWidget {
  const _OrderSummaryCard({
    required this.balance,
    required this.riskPercent,
    required this.slPoints,
    required this.tickValue,
    required this.breakdown,
    required this.lotDecimals,
    required this.showTrancheDetail,
  });

  final double? balance;
  final double riskPercent;
  final double? slPoints;
  final double? tickValue;
  final _OrderBreakdown? breakdown;
  final int lotDecimals;
  final bool showTrancheDetail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = breakdown;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Order Breakdown', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            _SummaryInputRow(label: 'Balance', value: balance == null ? '--' : '\$${balance!.toStringAsFixed(2)}'),
            _SummaryInputRow(label: 'Risk %', value: '${riskPercent.toStringAsFixed(1)}%'),
            _SummaryInputRow(label: 'SL (pips)', value: slPoints == null ? '--' : slPoints!.toStringAsFixed(1)),
            _SummaryInputRow(label: 'Tick Value', value: tickValue == null ? '--' : tickValue!.toStringAsFixed(4)),
            const Divider(height: 20),
            if (data == null)
              Text(
                'Enter a stop loss to see the calculated position size.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              )
            else ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total Cash at Risk'),
                  Text('\$${data.cashAtRisk.toStringAsFixed(2)}', style: theme.textTheme.titleSmall),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total Calculated Volume'),
                  Text('${data.lotSize.toStringAsFixed(lotDecimals)} Lots', style: theme.textTheme.titleSmall),
                ],
              ),
              if (showTrancheDetail) ...[
                const SizedBox(height: 4),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  title: const Text('Tranche Breakdown'),
                  children: [
                    for (final tranche in data.tranches.tranches)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('${tranche.label} (${(tranche.percent * 100).toStringAsFixed(0)}%)'),
                            Text('${tranche.lots.toStringAsFixed(lotDecimals)} Lots'),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
              if (data.isBelowMinimum)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Risk/SL ratio yields lot size below broker minimum.',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SummaryInputRow extends StatelessWidget {
  const _SummaryInputRow({required this.label, required this.value});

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

