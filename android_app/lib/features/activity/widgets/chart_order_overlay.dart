import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/grid_calculator.dart';
import '../../../core/utils/order_validation.dart';
import '../../../core/utils/price_axis_mapper.dart';
import '../../../core/utils/price_points_converter.dart';
import '../../../core/utils/risk_calculator.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/widgets/risk_preset_selector.dart';
import '../state/chart_order_draft.dart';
import '../state/chart_order_draft_notifier.dart';
import 'draggable_chart_line.dart';

typedef _LiveMarket = ({double bid, double ask, double pipSize, int digits});

/// MT5-style interactive order builder that sits on top of
/// TradingViewChartScreen's WebView. Draws its own independent, zoomable
/// price scale (see PriceAxisMapper's doc comment for why -- the free
/// TradingView embed exposes no JS API to read back into) and drags
/// Entry/SL/TP or Grid Upper/Lower Bound lines against it.
///
/// Only ever allows execution when [symbol] matches the EA's own attached
/// chart symbol (same restriction as execution_tab.dart/
/// strategy_x_grid_form.dart's `_liveMarket`/`_liveSymbolSpecs`) -- Market
/// Watch charts exist for symbols the EA isn't necessarily trading, and
/// there is no live bid/ask/tick/lot-size data for those.
class ChartOrderOverlay extends ConsumerStatefulWidget {
  const ChartOrderOverlay({super.key, required this.symbol});

  final String symbol;

  @override
  ConsumerState<ChartOrderOverlay> createState() => _ChartOrderOverlayState();
}

class _ChartOrderOverlayState extends ConsumerState<ChartOrderOverlay> {
  bool _active = false;
  double _pixelsPerPip = 25;
  bool _submitting = false;
  String? _submitError;

  late final TextEditingController _outerSlController;
  late final TextEditingController _gridLevelsController;

  @override
  void initState() {
    super.initState();
    final draft = ref.read(chartOrderDraftProvider);
    _outerSlController = TextEditingController(text: draft.outerSL?.toString() ?? '');
    _gridLevelsController = TextEditingController(text: draft.gridLevels.toString());
  }

  @override
  void dispose() {
    _outerSlController.dispose();
    _gridLevelsController.dispose();
    super.dispose();
  }

  _LiveMarket? _liveMarket(state) {
    final symbolInfo = state.symbolInfo;
    final tick = state.latestTick;
    if (symbolInfo == null || tick == null) return null;
    if (symbolInfo.name.toUpperCase() != widget.symbol.toUpperCase()) return null;
    if (tick.symbol.toUpperCase() != widget.symbol.toUpperCase()) return null;
    return (bid: tick.bid, ask: tick.ask, pipSize: symbolInfo.pipSize, digits: symbolInfo.digits);
  }

  void _activate(_LiveMarket? market, ChartOrderDraft draft, ChartOrderDraftNotifier notifier) {
    setState(() => _active = true);
    if (market == null) return;
    final reference = draft.side == OrderSide.buy ? market.ask : market.bid;
    if (draft.strategy == ChartTradeStrategy.marketOrder) {
      notifier.seedMarketOrder(referencePrice: reference, pipSize: market.pipSize, side: draft.side);
    } else {
      notifier.seedGrid(referencePrice: (market.bid + market.ask) / 2, pipSize: market.pipSize);
    }
  }

  void _deactivate(ChartOrderDraftNotifier notifier) {
    notifier.reset();
    setState(() {
      _active = false;
      _submitError = null;
      _outerSlController.clear();
      _gridLevelsController.text = '5';
    });
  }

  void _zoom(double factor) => setState(() => _pixelsPerPip = (_pixelsPerPip * factor).clamp(5, 150));

  double? _computeCenterPrice(ChartOrderDraft draft, double? referencePrice) {
    final prices = <double>[if (referencePrice != null) referencePrice];
    if (draft.strategy == ChartTradeStrategy.marketOrder) {
      if (draft.stopLoss != null) prices.add(draft.stopLoss!);
      if (draft.takeProfit != null) prices.add(draft.takeProfit!);
    } else {
      if (draft.rangeStart != null) prices.add(draft.rangeStart!);
      if (draft.rangeEnd != null) prices.add(draft.rangeEnd!);
      if (draft.outerSL != null) prices.add(draft.outerSL!);
    }
    if (prices.isEmpty) return null;
    return prices.reduce((a, b) => a + b) / prices.length;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final draft = ref.watch(chartOrderDraftProvider);
    final notifier = ref.read(chartOrderDraftProvider.notifier);
    final showStrategyX = ref.watch(featureFlagsProvider.select((f) => f.showStrategyXMode));
    final market = _liveMarket(state);

    if (!_active) {
      return Align(
        alignment: Alignment.bottomRight,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FloatingActionButton.extended(
            heroTag: 'chart-new-order',
            onPressed: () => _activate(market, draft, notifier),
            icon: const Icon(Icons.add_chart),
            label: const Text('New Order'),
          ),
        ),
      );
    }

    final referencePrice = market != null ? (draft.side == OrderSide.buy ? market.ask : market.bid) : null;
    final centerPrice = _computeCenterPrice(draft, referencePrice);
    final pipSize = market?.pipSize ?? 0.0001;
    final digits = market?.digits ?? 5;

    return LayoutBuilder(
      builder: (context, constraints) {
        final mapper = PriceAxisMapper(
          centerPrice: centerPrice ?? 0,
          pixelsPerPip: _pixelsPerPip,
          pipSize: pipSize,
          viewportHeight: constraints.maxHeight,
        );

        final lines = <Widget>[
          if (centerPrice != null) ..._buildLines(mapper, draft, notifier, referencePrice, digits),
        ];

        return Stack(
          children: [
            ...lines,
            Positioned(
              top: 8,
              left: 8,
              right: 8,
              child: _TopControls(
                strategy: draft.strategy,
                side: draft.side,
                showStrategyX: showStrategyX,
                onStrategyChanged: (s) => notifier.setStrategy(s),
                onSideChanged: (s) => notifier.setSide(s),
                onZoomIn: () => _zoom(1.25),
                onZoomOut: () => _zoom(0.8),
                onClose: () => _deactivate(notifier),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _ControlPanel(
                symbol: widget.symbol,
                market: market,
                draft: draft,
                balance: state.balance,
                tickValue: state.symbolInfo?.tickValue,
                tickSize: state.symbolInfo?.tickSize,
                lotStep: state.symbolInfo?.volumeStep,
                minLot: state.symbolInfo?.volumeMin,
                maxLot: state.symbolInfo?.volumeMax,
                connected: state.connectionStatus == WebSocketConnectionStatus.connected,
                submitting: _submitting,
                submitError: _submitError,
                outerSlController: _outerSlController,
                gridLevelsController: _gridLevelsController,
                onRiskChanged: (v) => notifier.setRiskPercent(v),
                onOuterSlChanged: (v) => notifier.setOuterSL(v),
                onGridLevelsChanged: (v) => notifier.setGridLevels(v),
                onSubmitMarketOrder: () => _submitMarketOrder(market, draft),
                onSubmitGrid: () => _submitGrid(market, draft),
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _buildLines(
    PriceAxisMapper mapper,
    ChartOrderDraft draft,
    ChartOrderDraftNotifier notifier,
    double? referencePrice,
    int digits,
  ) {
    Widget positioned(double price, Widget child) {
      return Positioned(
        top: mapper.yForPrice(price) - DraggableChartLine.touchTargetHeight / 2,
        left: 0,
        right: 0,
        child: child,
      );
    }

    final widgets = <Widget>[];
    if (draft.strategy == ChartTradeStrategy.marketOrder) {
      if (referencePrice != null) {
        widgets.add(
          positioned(
            referencePrice,
            DraggableChartLine(
              label: 'ENTRY',
              priceText: referencePrice.toStringAsFixed(digits),
              color: Colors.blueGrey,
              editable: false,
            ),
          ),
        );
      }
      if (draft.stopLoss != null) {
        widgets.add(
          positioned(
            draft.stopLoss!,
            DraggableChartLine(
              label: 'SL',
              priceText: draft.stopLoss!.toStringAsFixed(digits),
              color: Colors.redAccent,
              onDragDelta: (dy) => notifier.setStopLoss(mapper.priceAfterDrag(draft.stopLoss!, dy)),
            ),
          ),
        );
      }
      if (draft.takeProfit != null) {
        widgets.add(
          positioned(
            draft.takeProfit!,
            DraggableChartLine(
              label: 'TP',
              priceText: draft.takeProfit!.toStringAsFixed(digits),
              color: Colors.green,
              onDragDelta: (dy) => notifier.setTakeProfit(mapper.priceAfterDrag(draft.takeProfit!, dy)),
            ),
          ),
        );
      }
    } else {
      if (draft.rangeEnd != null) {
        widgets.add(
          positioned(
            draft.rangeEnd!,
            DraggableChartLine(
              label: 'UPPER',
              priceText: draft.rangeEnd!.toStringAsFixed(digits),
              color: Colors.lightBlueAccent,
              onDragDelta: (dy) => notifier.setRangeEnd(mapper.priceAfterDrag(draft.rangeEnd!, dy)),
            ),
          ),
        );
      }
      if (draft.rangeStart != null) {
        widgets.add(
          positioned(
            draft.rangeStart!,
            DraggableChartLine(
              label: 'LOWER',
              priceText: draft.rangeStart!.toStringAsFixed(digits),
              color: Colors.orange,
              onDragDelta: (dy) => notifier.setRangeStart(mapper.priceAfterDrag(draft.rangeStart!, dy)),
            ),
          ),
        );
      }
      if (draft.outerSL != null) {
        widgets.add(
          positioned(
            draft.outerSL!,
            DraggableChartLine(
              label: 'OUTER SL',
              priceText: draft.outerSL!.toStringAsFixed(digits),
              color: Colors.grey,
              editable: false,
            ),
          ),
        );
      }
    }
    return widgets;
  }

  Future<void> _submitMarketOrder(_LiveMarket? market, ChartOrderDraft draft) async {
    if (market == null || draft.stopLoss == null) return;
    final notifier = ref.read(dashboardProvider.notifier);

    final slError = validateStopLossPrice(side: draft.side, stopLossPrice: draft.stopLoss!, bid: market.bid, ask: market.ask);
    if (slError != null) {
      setState(() => _submitError = slError);
      return;
    }
    final tpError = validateTakeProfitPrice(side: draft.side, takeProfitPrice: draft.takeProfit, bid: market.bid, ask: market.ask);
    if (tpError != null) {
      setState(() => _submitError = tpError);
      return;
    }
    setState(() => _submitError = null);

    final breakdown = _marketBreakdown(market, draft, ref.read(dashboardProvider).balance, ref.read(dashboardProvider).symbolInfo);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm order'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${draft.side.wireValue} ${widget.symbol}'),
            Text('Stop loss: ${draft.stopLoss!.toStringAsFixed(market.digits)}'),
            Text('Take profit: ${draft.takeProfit == null ? '--' : draft.takeProfit!.toStringAsFixed(market.digits)}'),
            if (breakdown != null) Text('Lot size: ${breakdown.lotSize.toStringAsFixed(2)} (~\$${breakdown.cashAtRisk.toStringAsFixed(2)} at risk)'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Place Order')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _submitting = true);
    final orderId = notifier.submitOrder(
      symbol: widget.symbol,
      side: draft.side,
      volume: draft.riskPercent,
      stopLoss: draft.stopLoss!,
      takeProfit: draft.takeProfit,
      broadcast: draft.broadcast,
    );
    if (!mounted) return;
    setState(() => _submitting = false);

    if (orderId == null) {
      setState(() => _submitError = 'Order was not sent -- check the connection.');
      return;
    }
    _deactivate(ref.read(chartOrderDraftProvider.notifier));
  }

  Future<void> _submitGrid(_LiveMarket? market, ChartOrderDraft draft) async {
    if (draft.rangeStart == null || draft.rangeEnd == null || draft.outerSL == null) return;
    final symbolInfo = ref.read(dashboardProvider).symbolInfo;
    if (symbolInfo == null) return;

    final outerError = validateGridOuterStopLoss(
      direction: draft.side,
      outerStopLoss: draft.outerSL!,
      rangeStart: draft.rangeStart!,
      rangeEnd: draft.rangeEnd!,
    );
    if (outerError != null) {
      setState(() => _submitError = outerError);
      return;
    }
    setState(() => _submitError = null);

    final notifier = ref.read(dashboardProvider.notifier);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm grid deploy'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${draft.side.wireValue} ${widget.symbol}'),
            Text('Range: ${draft.rangeStart!.toStringAsFixed(symbolInfo.digits)} -- ${draft.rangeEnd!.toStringAsFixed(symbolInfo.digits)}'),
            Text('Grid Levels: ${draft.gridLevels}'),
            Text('Outer SL: ${draft.outerSL!.toStringAsFixed(symbolInfo.digits)}'),
            Text('Total Risk: ${draft.riskPercent.toStringAsFixed(1)}%'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Deploy Grid')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategyXGrid(
      symbol: widget.symbol,
      direction: draft.side,
      rangeStart: draft.rangeStart!,
      rangeEnd: draft.rangeEnd!,
      gridLevels: draft.gridLevels,
      outerSL: draft.outerSL!,
      totalRiskPercent: draft.riskPercent,
      broadcast: draft.broadcast,
    );
    if (!mounted) return;
    setState(() => _submitting = false);

    if (deployId == null) {
      setState(() => _submitError = 'Grid was not sent -- check the connection.');
      return;
    }
    _deactivate(ref.read(chartOrderDraftProvider.notifier));
  }

  ({double cashAtRisk, double lotSize})? _marketBreakdown(_LiveMarket market, ChartOrderDraft draft, double? balance, symbolInfo) {
    if (balance == null || balance <= 0 || symbolInfo == null || draft.stopLoss == null) return null;
    final reference = draft.side == OrderSide.buy ? market.ask : market.bid;
    final slPoints = pointsBetween(priceA: reference, priceB: draft.stopLoss!, point: market.pipSize);
    if (slPoints <= 0) return null;
    try {
      final risk = RiskCalculator.calculateLotSize(
        accountValue: balance,
        riskPercent: draft.riskPercent,
        stopLossPoints: slPoints,
        tickValue: symbolInfo.tickValue,
        lotStep: symbolInfo.volumeStep,
        minLot: symbolInfo.volumeMin,
        maxLot: symbolInfo.volumeMax,
      );
      return (cashAtRisk: balance * (draft.riskPercent / 100), lotSize: risk.lotSize);
    } catch (_) {
      return null;
    }
  }
}

class _TopControls extends StatelessWidget {
  const _TopControls({
    required this.strategy,
    required this.side,
    required this.showStrategyX,
    required this.onStrategyChanged,
    required this.onSideChanged,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onClose,
  });

  final ChartTradeStrategy strategy;
  final OrderSide side;
  final bool showStrategyX;
  final ValueChanged<ChartTradeStrategy> onStrategyChanged;
  final ValueChanged<OrderSide> onSideChanged;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              if (showStrategyX)
                SegmentedButton<ChartTradeStrategy>(
                  segments: const [
                    ButtonSegment(value: ChartTradeStrategy.marketOrder, label: Text('Order')),
                    ButtonSegment(value: ChartTradeStrategy.grid, label: Text('Grid')),
                  ],
                  selected: {strategy},
                  onSelectionChanged: (s) => onStrategyChanged(s.first),
                ),
              const SizedBox(width: 8),
              SegmentedButton<OrderSide>(
                segments: const [
                  ButtonSegment(value: OrderSide.buy, label: Text('BUY')),
                  ButtonSegment(value: OrderSide.sell, label: Text('SELL')),
                ],
                selected: {side},
                onSelectionChanged: (s) => onSideChanged(s.first),
              ),
              const SizedBox(width: 4),
              IconButton(icon: const Icon(Icons.zoom_in), tooltip: 'Zoom in', onPressed: onZoomIn),
              IconButton(icon: const Icon(Icons.zoom_out), tooltip: 'Zoom out', onPressed: onZoomOut),
              IconButton(icon: const Icon(Icons.close), tooltip: 'Cancel order', onPressed: onClose),
            ],
          ),
        ),
      ),
    );
  }
}

class _ControlPanel extends StatelessWidget {
  const _ControlPanel({
    required this.symbol,
    required this.market,
    required this.draft,
    required this.balance,
    required this.tickValue,
    required this.tickSize,
    required this.lotStep,
    required this.minLot,
    required this.maxLot,
    required this.connected,
    required this.submitting,
    required this.submitError,
    required this.outerSlController,
    required this.gridLevelsController,
    required this.onRiskChanged,
    required this.onOuterSlChanged,
    required this.onGridLevelsChanged,
    required this.onSubmitMarketOrder,
    required this.onSubmitGrid,
  });

  final String symbol;
  final _LiveMarket? market;
  final ChartOrderDraft draft;
  final double? balance;
  final double? tickValue;
  final double? tickSize;
  final double? lotStep;
  final double? minLot;
  final double? maxLot;
  final bool connected;
  final bool submitting;
  final String? submitError;
  final TextEditingController outerSlController;
  final TextEditingController gridLevelsController;
  final ValueChanged<double> onRiskChanged;
  final ValueChanged<double?> onOuterSlChanged;
  final ValueChanged<int> onGridLevelsChanged;
  final VoidCallback onSubmitMarketOrder;
  final VoidCallback onSubmitGrid;

  GridPlan? _gridPlan() {
    if (market == null || balance == null || balance! <= 0) return null;
    if (tickValue == null || tickSize == null || lotStep == null || minLot == null || maxLot == null) return null;
    final start = draft.rangeStart;
    final end = draft.rangeEnd;
    final outerSl = draft.outerSL;
    if (start == null || end == null || start == end || outerSl == null || outerSl <= 0) return null;
    if (draft.gridLevels < 2) return null;
    if (validateGridOuterStopLoss(direction: draft.side, outerStopLoss: outerSl, rangeStart: start, rangeEnd: end) != null) return null;
    try {
      return calculateGridPlan(
        balance: balance!,
        totalRiskPercent: draft.riskPercent,
        rangeStart: start,
        rangeEnd: end,
        gridLevels: draft.gridLevels,
        outerStopLoss: outerSl,
        tickValue: tickValue!,
        tickSize: tickSize!,
        lotStep: lotStep!,
        minLot: minLot!,
        maxLot: maxLot!,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isGrid = draft.strategy == ChartTradeStrategy.grid;
    final buyColor = Colors.green.shade600;
    final sellColor = theme.colorScheme.error;

    return Material(
      color: theme.colorScheme.surface.withValues(alpha: 0.96),
      elevation: 8,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (market == null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'No live price for $symbol -- switch the chart to your EA\'s attached symbol to trade.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ),
            if (!isGrid) ...[
              Text('Risk: ${draft.riskPercent.toStringAsFixed(1)}%', style: theme.textTheme.labelLarge),
              RiskPresetSelector(selectedPercent: draft.riskPercent, onChanged: onRiskChanged),
            ] else ...[
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: gridLevelsController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Grid Levels', isDense: true),
                      onChanged: (v) {
                        final parsed = int.tryParse(v.trim());
                        if (parsed != null && parsed >= 2) onGridLevelsChanged(parsed);
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: outerSlController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Outer SL (price)', isDense: true),
                      onChanged: (v) => onOuterSlChanged(double.tryParse(v.trim())),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text('Total Risk: ${draft.riskPercent.toStringAsFixed(1)}%', style: theme.textTheme.labelLarge),
              Slider(
                value: draft.riskPercent,
                min: 0.1,
                max: 20,
                divisions: 199,
                label: '${draft.riskPercent.toStringAsFixed(1)}%',
                onChanged: onRiskChanged,
              ),
            ],
            const SizedBox(height: 4),
            if (isGrid)
              Builder(
                builder: (context) {
                  final plan = _gridPlan();
                  return Text(
                    plan == null
                        ? 'Set a valid range, grid levels, and outer SL to preview lot size.'
                        : 'Total: ${plan.totalLots.toStringAsFixed(2)} lots  (~\$${plan.totalRiskMoney.toStringAsFixed(2)} at risk, ${plan.levels.length}/${draft.gridLevels} levels)',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                  );
                },
              ),
            if (submitError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(submitError!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: isGrid ? null : (draft.side == OrderSide.buy ? buyColor : sellColor)),
                onPressed: connected && !submitting && market != null ? (isGrid ? onSubmitGrid : onSubmitMarketOrder) : null,
                child: Text(
                  !connected
                      ? 'Not connected'
                      : isGrid
                          ? 'DEPLOY GRID'
                          : (draft.side == OrderSide.buy ? 'BUY' : 'SELL'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
