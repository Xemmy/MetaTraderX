import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/grid_calculator.dart';
import '../../../core/utils/price_points_converter.dart';
import '../../../widgets/symbol_selector_widget.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_notifier.dart';
import 'feature_info_icon.dart';
import 'market_preview.dart';
import 'quick_offset_chips.dart';

/// Pip-width presets for "extend the range from the current price" (in
/// the direction the grid actually trades -- below price for a BUY grid,
/// above it for a SELL grid), pip offsets for "extend the outer SL past
/// the range", and risk:reward ratios for "auto-fill the TP ladder off
/// the outer SL's risk distance" -- all three are quick-set chip rows below.
const _rangeWidthPresets = [50.0, 100.0, 200.0, 500.0];
const _outerSlOffsetPresets = [20.0, 50.0, 100.0];
const _riskRewardRatios = [1.0, 2.0, 3.0];

/// Strategy X Grid tab: deploys a price-range grid (Direction, Range Start,
/// Range End, Grid Levels, Outer SL, Total Risk %) via DEPLOY_STRATEGY_X.
/// Every level shares the same direction and the one outer SL -- a BUY
/// leg's stop must sit below its entry and a SELL leg's must sit above it,
/// so the direction is never inferred and the outer SL must clear the
/// *entire* range on the correct side (see grid_calculator.dart's
/// validateGridOuterStopLoss). Unlike the Market Order tab this doesn't
/// need a live tick to submit -- the EA resolves market-vs-pending per
/// level against its own current price at deploy time -- but the
/// per-level lot size preview needs the live symbol specs (tick
/// value/size, volume step/min/max), which only exist for the EA's own
/// attached chart symbol.
class StrategyXGridForm extends ConsumerStatefulWidget {
  const StrategyXGridForm({super.key});

  @override
  ConsumerState<StrategyXGridForm> createState() => _StrategyXGridFormState();
}

class _StrategyXGridFormState extends ConsumerState<StrategyXGridForm> {
  final _formKey = GlobalKey<FormState>();
  final _rangeStartController = TextEditingController();
  final _rangeEndController = TextEditingController();
  final _gridLevelsController = TextEditingController(text: '5');
  final _outerSlController = TextEditingController();
  final _tp1Controller = TextEditingController();
  final _tp2Controller = TextEditingController();
  final _tp3Controller = TextEditingController();

  OrderSide _direction = OrderSide.buy;
  double _totalRiskPercent = 2.0;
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
    for (final controller in [
      _rangeStartController,
      _rangeEndController,
      _gridLevelsController,
      _outerSlController,
      _tp1Controller,
      _tp2Controller,
      _tp3Controller,
    ]) {
      controller.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _rangeStartController.dispose();
    _rangeEndController.dispose();
    _gridLevelsController.dispose();
    _outerSlController.dispose();
    _tp1Controller.dispose();
    _tp2Controller.dispose();
    _tp3Controller.dispose();
    super.dispose();
  }

  int? get _gridLevels => int.tryParse(_gridLevelsController.text.trim());
  double? get _rangeStart => double.tryParse(_rangeStartController.text.trim());
  double? get _rangeEnd => double.tryParse(_rangeEndController.text.trim());
  double? get _outerSl => double.tryParse(_outerSlController.text.trim());
  double? get _tp1 => double.tryParse(_tp1Controller.text.trim());
  double? get _tp2 => double.tryParse(_tp2Controller.text.trim());
  double? get _tp3 => double.tryParse(_tp3Controller.text.trim());

  /// Live tick-value/tick-size/volume specs for the typed symbol -- only
  /// ever available when it matches the EA's own attached chart symbol,
  /// same limitation as PlaceOrderScreen's points-distance mode.
  ({double tickValue, double tickSize, double lotStep, double minLot, double maxLot})? _liveSymbolSpecs() {
    final symbolInfo = ref.read(dashboardProvider).symbolInfo;
    final typed = _symbol.trim();
    if (symbolInfo == null || typed.isEmpty) return null;
    if (symbolInfo.name.toUpperCase() != typed.toUpperCase()) return null;
    return (
      tickValue: symbolInfo.tickValue,
      tickSize: symbolInfo.tickSize,
      lotStep: symbolInfo.volumeStep,
      minLot: symbolInfo.volumeMin,
      maxLot: symbolInfo.volumeMax,
    );
  }

  /// Live bid/ask/point/digits for the typed symbol -- same limitation as
  /// [_liveSymbolSpecs] (and execution_tab.dart's `_liveMarket`): only
  /// available when it matches the EA's own attached chart symbol. Powers
  /// the quick-set chips below, which need an actual current price to
  /// offset from.
  ({double bid, double ask, double pipSize, int digits})? _liveMarket() {
    final state = ref.read(dashboardProvider);
    final symbolInfo = state.symbolInfo;
    final tick = state.latestTick;
    final typed = _symbol.trim();
    if (symbolInfo == null || tick == null || typed.isEmpty) return null;
    if (symbolInfo.name.toUpperCase() != typed.toUpperCase()) return null;
    if (tick.symbol.toUpperCase() != typed.toUpperCase()) return null;
    return (bid: tick.bid, ask: tick.ask, pipSize: symbolInfo.pipSize, digits: symbolInfo.digits);
  }

  /// Sets Range Start/Range End from the current mid-price, extending
  /// [widthPips] in the direction the grid actually trades: below price
  /// for a BUY grid (buying the dip as price falls into the range), above
  /// price for a SELL grid -- never straddling the current price, since a
  /// grid level on the wrong side of price would just fill immediately as
  /// a market order instead of sitting as a pending level. Range Start is
  /// always the near edge (current price), Range End the far edge.
  void _applyRangeAroundMid(double widthPips, ({double bid, double ask, double pipSize, int digits}) market) {
    final mid = (market.bid + market.ask) / 2;
    final isBuy = _direction == OrderSide.buy;
    final far = priceFromPoints(referencePrice: mid, points: widthPips, point: market.pipSize, above: !isBuy);
    // Both controllers already carry a listener (see initState) that
    // triggers a rebuild on change, so no explicit setState needed here.
    _rangeStartController.text = mid.toStringAsFixed(market.digits);
    _rangeEndController.text = far.toStringAsFixed(market.digits);
  }

  /// Extends the Outer SL [offsetPips] beyond whichever end of the
  /// currently entered range sits on the stop side for [_direction] --
  /// below the range for BUY, above it for SELL (see
  /// grid_calculator.dart's validateGridOuterStopLoss for why only that
  /// side is ever valid for a shared outer SL).
  void _applyOuterSlOffset(double offsetPips, ({double bid, double ask, double pipSize, int digits}) market) {
    final start = _rangeStart;
    final end = _rangeEnd;
    if (start == null || end == null) return;
    final isBuy = _direction == OrderSide.buy;
    final edge = isBuy ? (start < end ? start : end) : (start > end ? start : end);
    final outerSl = priceFromPoints(referencePrice: edge, points: offsetPips, point: market.pipSize, above: !isBuy);
    _outerSlController.text = outerSl.toStringAsFixed(market.digits);
  }

  /// Auto-fills TP1/TP2/TP3 as a 1R/2R/3R ladder off the range's near edge
  /// (closest to current price), scaled by [ratio] -- e.g. ratio 2 gives
  /// TP1=2R, TP2=4R, TP3=6R. R is the price distance from that near edge
  /// to the Outer SL, i.e. the same risk distance the outer stop already
  /// represents for the grid. Every field it fills stays a plain,
  /// independently editable TextFormField, so the ladder is just a
  /// starting point the trader can hand-tune afterward.
  void _applyRiskRewardTps(double ratio, ({double bid, double ask, double pipSize, int digits}) market) {
    final start = _rangeStart;
    final end = _rangeEnd;
    final outerSl = _outerSl;
    if (start == null || end == null || outerSl == null) return;
    final isBuy = _direction == OrderSide.buy;
    final nearEdge = isBuy ? math.max(start, end) : math.min(start, end);
    final risk = (nearEdge - outerSl).abs();
    if (risk <= 0) return;
    final reward = risk * ratio;
    final sign = isBuy ? 1 : -1;
    final tp1 = nearEdge + sign * reward;
    final tp2 = nearEdge + sign * reward * 2;
    final tp3 = nearEdge + sign * reward * 3;
    _tp1Controller.text = tp1.toStringAsFixed(market.digits);
    _tp2Controller.text = tp2.toStringAsFixed(market.digits);
    _tp3Controller.text = tp3.toStringAsFixed(market.digits);
  }

  GridPlan? _computeGridPlan(double? balance) {
    final specs = _liveSymbolSpecs();
    final levels = _gridLevels;
    final start = _rangeStart;
    final end = _rangeEnd;
    final outerSl = _outerSl;
    if (specs == null || balance == null || balance <= 0) return null;
    if (levels == null || levels < 2 || start == null || end == null || start == end || outerSl == null || outerSl <= 0) {
      return null;
    }
    if (validateGridOuterStopLoss(direction: _direction, outerStopLoss: outerSl, rangeStart: start, rangeEnd: end) != null) {
      return null;
    }

    try {
      return calculateGridPlan(
        balance: balance,
        totalRiskPercent: _totalRiskPercent,
        rangeStart: start,
        rangeEnd: end,
        gridLevels: levels,
        outerStopLoss: outerSl,
        tickValue: specs.tickValue,
        tickSize: specs.tickSize,
        lotStep: specs.lotStep,
        minLot: specs.minLot,
        maxLot: specs.maxLot,
      );
    } catch (_) {
      return null;
    }
  }

  /// Validates one TP1/TP2/TP3 field ([bucket] 0/1/2) -- blank is valid
  /// (that bucket just runs with no fixed take-profit). Skips the
  /// bucket-range check until Range Start/End/Grid Levels are all filled in,
  /// same as how Outer SL's validator defers to _rangeStart/_rangeEnd.
  String? _validateTp(String? value, int bucket) {
    if (value == null || value.trim().isEmpty) return null;
    final tp = double.tryParse(value.trim());
    if (tp == null || tp <= 0) return 'Must be a positive price';
    final levels = _gridLevels;
    final start = _rangeStart;
    final end = _rangeEnd;
    if (levels == null || levels < 2 || start == null || end == null || start == end) return null;
    return validateGridTpLevel(
      direction: _direction,
      tp: tp,
      bucket: bucket,
      gridLevels: levels,
      rangeStart: start,
      rangeEnd: end,
    );
  }

  List<GridTpProjection> _computeTpProjections(GridPlan? plan) {
    final specs = _liveSymbolSpecs();
    final levels = _gridLevels;
    if (plan == null || specs == null || levels == null) return const [];
    return estimateGridTpProjections(
      plan: plan,
      gridLevels: levels,
      direction: _direction,
      tickValue: specs.tickValue,
      tickSize: specs.tickSize,
      tp1: _tp1,
      tp2: _tp2,
      tp3: _tp3,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final enableBroadcast = ref.watch(featureFlagsProvider.select((f) => f.enableTradeCopierBroadcast));
    final plan = _computeGridPlan(state.balance);
    final blockedByEmptyPlan = plan != null && plan.levels.isEmpty;
    final market = _liveMarket();

    return SafeArea(
      child: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (market != null) MarketPreview(bid: market.bid, ask: market.ask),
            SymbolSelectorWidget(
              selected: _symbol.isEmpty ? const [] : [_symbol],
              errorText: _symbolError,
              onSelectionChanged: (symbols) => setState(() {
                _symbol = symbols.isEmpty ? '' : symbols.first;
                _symbolError = null;
              }),
            ),
            const SizedBox(height: 16),
            SegmentedButton<OrderSide>(
              segments: const [
                ButtonSegment(value: OrderSide.buy, label: Text('BUY')),
                ButtonSegment(value: OrderSide.sell, label: Text('SELL')),
              ],
              selected: {_direction},
              onSelectionChanged: (selection) => setState(() => _direction = selection.first),
            ),
            const SizedBox(height: 4),
            Text(
              'Every level in the grid is a $_directionLabel order -- a shared outer SL can only be valid on one side.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _rangeStartController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Range Start'),
                    validator: (value) => _validateRequiredNumber(value, 'Range Start'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _rangeEndController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Range End'),
                    validator: (value) {
                      final requiredError = _validateRequiredNumber(value, 'Range End');
                      if (requiredError != null) return requiredError;
                      if (double.parse(value!.trim()) == double.parse(_rangeStartController.text.trim())) {
                        return 'Must differ from Range Start';
                      }
                      return null;
                    },
                  ),
                ),
              ],
            ),
            if (market != null) ...[
              const SizedBox(height: 8),
              QuickOffsetChips(
                label: 'Extend range from current price (${_direction == OrderSide.buy ? 'below' : 'above'})',
                offsets: _rangeWidthPresets,
                onSelected: (width) => _applyRangeAroundMid(width, market),
              ),
            ],
            const SizedBox(height: 16),
            TextFormField(
              controller: _gridLevelsController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Grid Levels'),
              validator: (value) {
                if (value == null || value.trim().isEmpty) return 'Grid Levels is required';
                final parsed = int.tryParse(value.trim());
                if (parsed == null || parsed < 2 || parsed > 20) return 'Must be a whole number between 2 and 20';
                return null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _outerSlController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Outer SL (price)'),
              validator: (value) {
                final requiredError = _validateRequiredNumber(value, 'Outer SL');
                if (requiredError != null) return requiredError;
                final start = _rangeStart;
                final end = _rangeEnd;
                if (start == null || end == null) return null;
                return validateGridOuterStopLoss(
                  direction: _direction,
                  outerStopLoss: double.parse(value!.trim()),
                  rangeStart: start,
                  rangeEnd: end,
                );
              },
            ),
            if (market != null && _rangeStart != null && _rangeEnd != null) ...[
              const SizedBox(height: 8),
              QuickOffsetChips(
                label: 'Extend beyond the range (${_direction == OrderSide.buy ? 'below' : 'above'})',
                offsets: _outerSlOffsetPresets,
                onSelected: (offset) => _applyOuterSlOffset(offset, market),
              ),
            ],
            const SizedBox(height: 24),
            Row(
              children: [
                Text('Take-Profit Ladder (optional)', style: Theme.of(context).textTheme.titleMedium),
                const FeatureInfoIcon(
                  title: 'Take-Profit Ladder (TP1/TP2/TP3)',
                  explanation:
                      'Splits the grid\'s levels into thirds by price -- the closest third to Range '
                      'Start gets TP1, the middle third TP2, the furthest third TP3 -- and gives '
                      'every leg in a bucket that bucket\'s price as its own take-profit. Leave a '
                      'field blank to leave that third of the grid running with no fixed take-profit '
                      '(a runner), same as before this feature existed. The first time a TP1 leg '
                      'actually fills at its take-profit (not a stop-out, not a manual close), the EA '
                      'automatically moves every other still-open, currently-winning leg of this same '
                      'grid to its own breakeven, and closes the worst-performing legs of this grid '
                      '(ranked by floating P&L per lot) -- the percentage is set on the EA '
                      '(InpGridTP1ClosePct, default 50%). This never touches any other grid or account.',
                  example: 'A 9-level BUY grid: levels 0-2 target TP1, 3-5 target TP2, 6-8 target TP3. '
                      'Price rises and fills a TP1 leg. The EA immediately moves every other winning '
                      'leg\'s stop to its own breakeven, and force-closes the worst 50% of the '
                      'remaining legs (by floating P&L per lot) -- leaving the rest to run toward '
                      'TP2/TP3 with reduced risk.',
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (market != null && _rangeStart != null && _rangeEnd != null && _outerSl != null) ...[
              QuickOffsetChips(
                label: 'Auto-fill TP1/TP2/TP3 from risk:reward (off Outer SL risk)',
                offsets: _riskRewardRatios,
                chipLabelBuilder: (ratio) => '1:${ratio.toStringAsFixed(0)}',
                onSelected: (ratio) => _applyRiskRewardTps(ratio, market),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _tp1Controller,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'TP1 (price)'),
                    validator: (value) => _validateTp(value, 0),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: _tp2Controller,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'TP2 (price)'),
                    validator: (value) => _validateTp(value, 1),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: _tp3Controller,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'TP3 (price)'),
                    validator: (value) => _validateTp(value, 2),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Total Risk: ${_totalRiskPercent.toStringAsFixed(1)}%', style: Theme.of(context).textTheme.titleMedium),
            Slider(
              value: _totalRiskPercent,
              min: 0.1,
              max: 20,
              divisions: 199,
              label: '${_totalRiskPercent.toStringAsFixed(1)}%',
              onChanged: (value) => setState(() => _totalRiskPercent = value),
            ),
            if (enableBroadcast) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Broadcast to all accounts (Trade Copier)'),
                subtitle: const Text('Deploys this grid to every connected MT5 terminal simultaneously.'),
                value: _broadcast,
                onChanged: (value) => setState(() => _broadcast = value),
              ),
            ],
            const SizedBox(height: 16),
            _GridSummaryCard(
              plan: plan,
              requestedLevels: _gridLevels,
              showLevelDetail: ref.watch(featureFlagsProvider.select((f) => f.showDetailedTranchePreview)),
              tpProjections: _computeTpProjections(plan),
            ),
            const SizedBox(height: 24),
            if (_submitError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(_submitError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            FilledButton(
              onPressed: state.connectionStatus == WebSocketConnectionStatus.connected && !_submitting && !blockedByEmptyPlan
                  ? () => _onDeployPressed(context, notifier)
                  : null,
              child: Text(
                blockedByEmptyPlan
                    ? 'Risk/SL ratio yields no valid levels'
                    : (state.connectionStatus == WebSocketConnectionStatus.connected ? 'Deploy Grid' : 'Not connected'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String get _directionLabel => _direction == OrderSide.buy ? 'BUY' : 'SELL';

  String? _validateRequiredNumber(String? value, String label) {
    if (value == null || value.trim().isEmpty) return '$label is required';
    final parsed = double.tryParse(value.trim());
    if (parsed == null || parsed <= 0) return '$label must be a positive number';
    return null;
  }

  Future<void> _onDeployPressed(BuildContext context, DashboardNotifier notifier) async {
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
    final rangeStart = double.parse(_rangeStartController.text.trim());
    final rangeEnd = double.parse(_rangeEndController.text.trim());
    final gridLevels = int.parse(_gridLevelsController.text.trim());
    final outerSL = double.parse(_outerSlController.text.trim());
    final tp1 = _tp1;
    final tp2 = _tp2;
    final tp3 = _tp3;

    final confirmed = await _showConfirmationDialog(
      context,
      symbol: symbol,
      direction: _direction,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: gridLevels,
      outerSL: outerSL,
      totalRiskPercent: _totalRiskPercent,
      tp1: tp1,
      tp2: tp2,
      tp3: tp3,
      broadcast: _broadcast,
    );
    if (confirmed != true || !context.mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategyXGrid(
      symbol: symbol,
      direction: _direction,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: gridLevels,
      outerSL: outerSL,
      totalRiskPercent: _totalRiskPercent,
      tp1: tp1,
      tp2: tp2,
      tp3: tp3,
      broadcast: _broadcast,
    );
    if (!context.mounted) return;
    setState(() => _submitting = false);

    if (deployId == null) {
      setState(() => _submitError = 'Grid was not sent -- check the connection.');
      return;
    }
    _rangeStartController.clear();
    _rangeEndController.clear();
    _outerSlController.clear();
    _tp1Controller.clear();
    _tp2Controller.clear();
    _tp3Controller.clear();
  }

  Future<bool?> _showConfirmationDialog(
    BuildContext context, {
    required String symbol,
    required OrderSide direction,
    required double rangeStart,
    required double rangeEnd,
    required int gridLevels,
    required double outerSL,
    required double totalRiskPercent,
    double? tp1,
    double? tp2,
    double? tp3,
    required bool broadcast,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm grid deploy'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${direction.wireValue} $symbol'),
            Text('Range: $rangeStart -- $rangeEnd'),
            Text('Grid Levels: $gridLevels'),
            Text('Outer SL: $outerSL'),
            Text('Total Risk: ${totalRiskPercent.toStringAsFixed(1)}%'),
            if (tp1 != null) Text('TP1: $tp1'),
            if (tp2 != null) Text('TP2: $tp2'),
            if (tp3 != null) Text('TP3: $tp3'),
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
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Deploy Grid')),
        ],
      ),
    );
  }
}

class _GridSummaryCard extends StatelessWidget {
  const _GridSummaryCard({required this.plan, required this.requestedLevels, this.showLevelDetail = true, this.tpProjections = const []});

  final GridPlan? plan;
  final int? requestedLevels;
  final bool showLevelDetail;
  final List<GridTpProjection> tpProjections;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = plan;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Grid Summary', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            if (data == null)
              Text(
                'Enter the range, grid levels, and a valid outer SL for the EA\'s attached symbol to see the calculated position size.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              )
            else ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total Cash at Risk'),
                  Text('\$${data.totalRiskMoney.toStringAsFixed(2)}', style: theme.textTheme.titleSmall),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total Volume'),
                  Text('${data.totalLots.toStringAsFixed(2)} Lots', style: theme.textTheme.titleSmall),
                ],
              ),
              if (tpProjections.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Approx. profit if hit', style: theme.textTheme.labelMedium),
                for (final projection in tpProjections)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('TP${projection.bucket + 1} (${projection.lots.toStringAsFixed(2)} lots)'),
                        Text('~\$${projection.estimatedProfit.toStringAsFixed(2)}', style: theme.textTheme.titleSmall),
                      ],
                    ),
                  ),
              ],
              if (showLevelDetail) ...[
                const SizedBox(height: 8),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  title: Text('Level Breakdown (${data.levels.length} of $requestedLevels)'),
                  children: [
                    for (final level in data.levels)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(level.price.toStringAsFixed(5)),
                            Text('${level.lots.toStringAsFixed(2)} Lots'),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
              if (data.levels.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Risk/SL ratio yields lot size below broker minimum for every level.',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                )
              else if (data.skippedLevels > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${data.skippedLevels} level(s) skipped -- computed lot size was below the broker minimum.',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
