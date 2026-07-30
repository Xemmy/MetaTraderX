import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/order_validation.dart';
import '../../../core/utils/price_points_converter.dart';
import '../../../core/utils/risk_calculator.dart';
import '../../../core/utils/tranche_splitter.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_notifier.dart';
import '../../dashboard/state/dashboard_state.dart';
import '../../dashboard/widgets/market_preview.dart';
import '../../dashboard/widgets/price_points_calculator.dart';
import '../../dashboard/widgets/quick_offset_chips.dart';
import '../../dashboard/widgets/risk_preset_selector.dart';
import '../../dashboard/widgets/strategy_x_grid_form.dart';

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
/// Manual Order vs. Strategy X Grid toggle (hidden entirely when the
/// Settings tab's showStrategyXMode flag is off -- Phase 2 Dynamic
/// Visibility Engine), the dynamic Risk Slider, and the persistent Order
/// Summary Card anchored above the execution button.
class ExecutionTab extends ConsumerWidget {
  const ExecutionTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final showStrategyX = ref.watch(featureFlagsProvider.select((f) => f.showStrategyXMode));

    if (!showStrategyX) {
      return const _MarketOrderTab();
    }

    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          const Material(
            child: TabBar(
              tabs: [
                Tab(text: 'Market Order'),
                Tab(text: 'Strategy X Grid'),
              ],
            ),
          ),
          const Expanded(
            child: TabBarView(
              children: [
                _MarketOrderTab(),
                StrategyXGridForm(),
              ],
            ),
          ),
        ],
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
  late final TextEditingController _symbolController;
  final _slController = TextEditingController();
  final _tpController = TextEditingController();
  final _commentController = TextEditingController();

  OrderSide _side = OrderSide.buy;
  _DistanceMode _mode = _DistanceMode.pips;
  late double _riskPercent;
  bool _broadcast = false;
  String? _submitError;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final state = ref.read(dashboardProvider);
    _symbolController = TextEditingController(text: state.symbolInfo?.name ?? '');
    _riskPercent = state.riskPresetPercent;
    _symbolController.addListener(() => setState(() {}));
    // Drives the Order Summary card's real-time recompute as the trader types.
    _slController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _symbolController.dispose();
    _slController.dispose();
    _tpController.dispose();
    _commentController.dispose();
    super.dispose();
  }

  /// Live tick/symbol specs only ever describe the EA's own attached chart
  /// symbol -- this is null whenever the typed symbol doesn't match it.
  ({double bid, double ask, double pipSize, int digits})? _liveMarket() {
    final state = ref.read(dashboardProvider);
    final symbolInfo = state.symbolInfo;
    final tick = state.latestTick;
    final typed = _symbolController.text.trim();
    if (symbolInfo == null || tick == null || typed.isEmpty) return null;
    if (symbolInfo.name.toUpperCase() != typed.toUpperCase()) return null;
    if (tick.symbol.toUpperCase() != typed.toUpperCase()) return null;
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
            TextFormField(
              controller: _symbolController,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Symbol', hintText: 'e.g. EURUSD'),
              validator: (value) => (value == null || value.trim().isEmpty) ? 'Symbol is required' : null,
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

    // Not uppercased: many brokers (Exness in particular) suffix symbol
    // names with a case-sensitive marker (e.g. "XAUUSDm") and SymbolSelect
    // on the EA side is case-sensitive, so forcing case here would make a
    // perfectly valid symbol unresolvable and reject the order with
    // "unknown symbol".
    final symbol = _symbolController.text.trim();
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

