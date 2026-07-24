import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/grid_calculator.dart';
import '../../../core/utils/price_points_converter.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_notifier.dart';
import 'market_preview.dart';
import 'quick_offset_chips.dart';

/// Half-width pip presets for "center the range around the current price"
/// and pip offsets for "extend the outer SL past the range" -- both
/// quick-set chip rows below.
const _rangeHalfWidthPresets = [50.0, 100.0, 200.0, 500.0];
const _outerSlOffsetPresets = [20.0, 50.0, 100.0];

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
  late final TextEditingController _symbolController;
  final _rangeStartController = TextEditingController();
  final _rangeEndController = TextEditingController();
  final _gridLevelsController = TextEditingController(text: '5');
  final _outerSlController = TextEditingController();

  OrderSide _direction = OrderSide.buy;
  double _totalRiskPercent = 2.0;
  bool _broadcast = false;
  String? _submitError;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final state = ref.read(dashboardProvider);
    _symbolController = TextEditingController(text: state.symbolInfo?.name ?? '');
    for (final controller in [_symbolController, _rangeStartController, _rangeEndController, _gridLevelsController, _outerSlController]) {
      controller.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _symbolController.dispose();
    _rangeStartController.dispose();
    _rangeEndController.dispose();
    _gridLevelsController.dispose();
    _outerSlController.dispose();
    super.dispose();
  }

  int? get _gridLevels => int.tryParse(_gridLevelsController.text.trim());
  double? get _rangeStart => double.tryParse(_rangeStartController.text.trim());
  double? get _rangeEnd => double.tryParse(_rangeEndController.text.trim());
  double? get _outerSl => double.tryParse(_outerSlController.text.trim());

  /// Live tick-value/tick-size/volume specs for the typed symbol -- only
  /// ever available when it matches the EA's own attached chart symbol,
  /// same limitation as PlaceOrderScreen's points-distance mode.
  ({double tickValue, double tickSize, double lotStep, double minLot, double maxLot})? _liveSymbolSpecs() {
    final symbolInfo = ref.read(dashboardProvider).symbolInfo;
    final typed = _symbolController.text.trim();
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
    final typed = _symbolController.text.trim();
    if (symbolInfo == null || tick == null || typed.isEmpty) return null;
    if (symbolInfo.name.toUpperCase() != typed.toUpperCase()) return null;
    if (tick.symbol.toUpperCase() != typed.toUpperCase()) return null;
    return (bid: tick.bid, ask: tick.ask, pipSize: symbolInfo.pipSize, digits: symbolInfo.digits);
  }

  /// Centers Range Start/Range End symmetrically around the current
  /// mid-price, [halfWidthPips] each side.
  void _applyRangeAroundMid(double halfWidthPips, ({double bid, double ask, double pipSize, int digits}) market) {
    final mid = (market.bid + market.ask) / 2;
    final lo = priceFromPoints(referencePrice: mid, points: halfWidthPips, point: market.pipSize, above: false);
    final hi = priceFromPoints(referencePrice: mid, points: halfWidthPips, point: market.pipSize, above: true);
    // Both controllers already carry a listener (see initState) that
    // triggers a rebuild on change, so no explicit setState needed here.
    _rangeStartController.text = lo.toStringAsFixed(market.digits);
    _rangeEndController.text = hi.toStringAsFixed(market.digits);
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
                label: 'Center range around current price (± half-width)',
                offsets: _rangeHalfWidthPresets,
                onSelected: (halfWidth) => _applyRangeAroundMid(halfWidth, market),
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

    // Not uppercased: many brokers (Exness in particular) suffix symbol
    // names with a case-sensitive marker (e.g. "XAUUSDm") and SymbolSelect
    // on the EA side is case-sensitive, so forcing case here would make a
    // perfectly valid symbol unresolvable and reject the deploy with
    // "unknown symbol".
    final symbol = _symbolController.text.trim();
    final rangeStart = double.parse(_rangeStartController.text.trim());
    final rangeEnd = double.parse(_rangeEndController.text.trim());
    final gridLevels = int.parse(_gridLevelsController.text.trim());
    final outerSL = double.parse(_outerSlController.text.trim());

    final confirmed = await _showConfirmationDialog(
      context,
      symbol: symbol,
      direction: _direction,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      gridLevels: gridLevels,
      outerSL: outerSL,
      totalRiskPercent: _totalRiskPercent,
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
  const _GridSummaryCard({required this.plan, required this.requestedLevels, this.showLevelDetail = true});

  final GridPlan? plan;
  final int? requestedLevels;
  final bool showLevelDetail;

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
