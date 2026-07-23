import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/utils/order_validation.dart';
import '../providers/dashboard_providers.dart';
import '../state/dashboard_notifier.dart';
import '../widgets/price_points_calculator.dart';

/// How the trader is entering the stop-loss/take-profit: as a distance in
/// points from the live price, or as an exact price level. Points mode
/// needs a live tick for the typed symbol -- there is none for anything
/// other than the EA's own attached chart symbol, so entry falls back to
/// exact-price mode whenever the typed symbol doesn't match.
enum _DistanceMode { points, price }

class PlaceOrderScreen extends ConsumerStatefulWidget {
  const PlaceOrderScreen({super.key});

  @override
  ConsumerState<PlaceOrderScreen> createState() => _PlaceOrderScreenState();
}

class _PlaceOrderScreenState extends ConsumerState<PlaceOrderScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _symbolController;
  final _slController = TextEditingController();
  final _tpController = TextEditingController();
  final _commentController = TextEditingController();

  OrderSide _side = OrderSide.buy;
  _DistanceMode _mode = _DistanceMode.points;
  late double _riskPercent;
  String? _submitError;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final state = ref.read(dashboardProvider);
    _symbolController = TextEditingController(text: state.symbolInfo?.name ?? '');
    _riskPercent = state.riskPresetPercent;
    _symbolController.addListener(() => setState(() {}));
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
  ({double bid, double ask, double point, int digits})? _liveMarket() {
    final state = ref.read(dashboardProvider);
    final symbolInfo = state.symbolInfo;
    final tick = state.latestTick;
    final typed = _symbolController.text.trim();
    if (symbolInfo == null || tick == null || typed.isEmpty) return null;
    if (symbolInfo.name.toUpperCase() != typed.toUpperCase()) return null;
    if (tick.symbol.toUpperCase() != typed.toUpperCase()) return null;
    return (bid: tick.bid, ask: tick.ask, point: symbolInfo.point, digits: symbolInfo.digits);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final market = _liveMarket();
    final canUsePointsMode = market != null;

    if (!canUsePointsMode && _mode == _DistanceMode.points) {
      // Typed symbol has no live tick (or was just changed) -- fall back
      // automatically rather than leaving the trader stuck on a mode that
      // can't be computed.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _mode = _DistanceMode.price);
      });
    }

    return Scaffold(
      appBar: AppBar(title: const Text('New Order')),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (market != null) _MarketPreview(bid: market.bid, ask: market.ask),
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
              if (canUsePointsMode)
                SegmentedButton<_DistanceMode>(
                  segments: const [
                    ButtonSegment(value: _DistanceMode.points, label: Text('Distance (points)')),
                    ButtonSegment(value: _DistanceMode.price, label: Text('Exact price')),
                  ],
                  selected: {_mode},
                  onSelectionChanged: (selection) => setState(() => _mode = selection.first),
                ),
              if (market != null) ...[
                const SizedBox(height: 16),
                PricePointsCalculator(
                  referencePrice: _side == OrderSide.buy ? market.ask : market.bid,
                  point: market.point,
                  digits: market.digits,
                  referenceLabel: _side == OrderSide.buy ? 'Ask' : 'Bid',
                ),
              ],
              const SizedBox(height: 16),
              TextFormField(
                controller: _slController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: _mode == _DistanceMode.points ? 'Stop loss (points)' : 'Stop loss (price)',
                ),
                validator: (value) => _validateRequiredNumber(value, 'Stop loss'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _tpController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: _mode == _DistanceMode.points ? 'Take profit (points, optional)' : 'Take profit (price, optional)',
                ),
                validator: (value) => value == null || value.trim().isEmpty ? null : _validateRequiredNumber(value, 'Take profit'),
              ),
              const SizedBox(height: 16),
              Text('Risk: ${_riskPercent.toStringAsFixed(1)}%', style: Theme.of(context).textTheme.titleMedium),
              Slider(
                value: _riskPercent,
                min: 0.1,
                max: 10,
                divisions: 99,
                label: '${_riskPercent.toStringAsFixed(1)}%',
                onChanged: (value) => setState(() => _riskPercent = value),
              ),
              const SizedBox(height: 8),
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
                onPressed: state.connectionStatus == WebSocketConnectionStatus.connected && !_submitting
                    ? () => _onSubmitPressed(context, notifier, market)
                    : null,
                child: Text(
                  state.connectionStatus == WebSocketConnectionStatus.connected ? 'Review Order' : 'Not connected',
                ),
              ),
            ],
          ),
        ),
      ),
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
    ({double bid, double ask, double point, int digits})? market,
  ) async {
    setState(() => _submitError = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final symbol = _symbolController.text.trim().toUpperCase();
    final slInput = double.parse(_slController.text.trim());
    final tpText = _tpController.text.trim();
    final tpInput = tpText.isEmpty ? null : double.parse(tpText);

    double stopLossPrice;
    double? takeProfitPrice;

    if (_mode == _DistanceMode.points && market != null) {
      stopLossPrice = stopLossPriceFromPoints(
        side: _side,
        points: slInput,
        point: market.point,
        bid: market.bid,
        ask: market.ask,
      );
      takeProfitPrice = tpInput == null
          ? null
          : takeProfitPriceFromPoints(side: _side, points: tpInput, point: market.point, bid: market.bid, ask: market.ask);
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
    );
    if (!context.mounted) return;
    setState(() => _submitting = false);

    if (orderId == null) {
      setState(() => _submitError = 'Order was not sent -- check the connection.');
      return;
    }
    Navigator.of(context).pop();
  }

  Future<bool?> _showConfirmationDialog(
    BuildContext context, {
    required String symbol,
    required OrderSide side,
    required double riskPercent,
    required double stopLossPrice,
    required double? takeProfitPrice,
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

class _MarketPreview extends StatelessWidget {
  const _MarketPreview({required this.bid, required this.ask});

  final double bid;
  final double ask;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(child: Text('Bid: ${bid.toStringAsFixed(5)}')),
          Expanded(child: Text('Ask: ${ask.toStringAsFixed(5)}')),
        ],
      ),
    );
  }
}
