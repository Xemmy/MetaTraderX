import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/format_money.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/grid_calculator.dart';
import '../../../core/utils/order_validation.dart';
import '../../../core/utils/price_axis_mapper.dart';
import '../../../core/utils/risk_calculator.dart';
import '../../copy_trade/copy_trade_ui.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../state/chart_order_draft.dart';
import '../state/chart_order_draft_notifier.dart';
import 'draggable_chart_line.dart';
import 'floating_trade_bar.dart';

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

  // Phase 2 "debounced state updates (50ms)": each draggable line tracks
  // its own optimistic price locally (updated every frame so the line
  // itself never lags the finger) while only pushing to
  // chartOrderDraftProvider -- which fans out into the risk/grid
  // recalculation the whole control panel re-renders on -- at most once
  // per throttle window. onDragEnd always flushes the final position, so
  // the committed draft is never left stale once the drag stops.
  var _slDrag = _ThrottledLineDrag();
  var _tpDrag = _ThrottledLineDrag();
  var _rangeStartDrag = _ThrottledLineDrag();
  var _rangeEndDrag = _ThrottledLineDrag();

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
      _slDrag = _ThrottledLineDrag();
      _tpDrag = _ThrottledLineDrag();
      _rangeStartDrag = _ThrottledLineDrag();
      _rangeEndDrag = _ThrottledLineDrag();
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
              child: FloatingTradeBar(
                symbol: widget.symbol,
                draft: draft,
                hasLivePrice: market != null,
                entryPrice: referencePrice,
                bid: market?.bid,
                ask: market?.ask,
                pipSize: market?.pipSize,
                digits: digits,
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

    final tokens = context.tokens;
    final widgets = <Widget>[];
    if (draft.strategy == ChartTradeStrategy.marketOrder) {
      if (referencePrice != null) {
        widgets.add(
          positioned(
            referencePrice,
            DraggableChartLine(
              label: 'ENTRY',
              priceText: referencePrice.toStringAsFixed(digits),
              color: tokens.textSecondary,
              editable: false,
            ),
          ),
        );
      }
      if (draft.stopLoss != null) {
        final displayPrice = _slDrag.displayPrice(draft.stopLoss!);
        widgets.add(
          positioned(
            displayPrice,
            DraggableChartLine(
              label: 'SL',
              priceText: displayPrice.toStringAsFixed(digits),
              color: tokens.negative,
              onDragDelta: (dy) => setState(
                () => _slDrag.onDelta(mapper.priceAfterDrag(_slDrag.displayPrice(draft.stopLoss!), dy), notifier.setStopLoss),
              ),
              onDragEnd: () => setState(() => _slDrag.onEnd(notifier.setStopLoss)),
            ),
          ),
        );
      }
      if (draft.takeProfit != null) {
        final displayPrice = _tpDrag.displayPrice(draft.takeProfit!);
        widgets.add(
          positioned(
            displayPrice,
            DraggableChartLine(
              label: 'TP',
              priceText: displayPrice.toStringAsFixed(digits),
              color: tokens.positive,
              onDragDelta: (dy) => setState(
                () => _tpDrag.onDelta(mapper.priceAfterDrag(_tpDrag.displayPrice(draft.takeProfit!), dy), notifier.setTakeProfit),
              ),
              onDragEnd: () => setState(() => _tpDrag.onEnd(notifier.setTakeProfit)),
            ),
          ),
        );
      }
    } else {
      if (draft.rangeEnd != null) {
        final displayPrice = _rangeEndDrag.displayPrice(draft.rangeEnd!);
        widgets.add(
          positioned(
            displayPrice,
            DraggableChartLine(
              label: 'UPPER',
              priceText: displayPrice.toStringAsFixed(digits),
              color: tokens.brand,
              onDragDelta: (dy) => setState(
                () => _rangeEndDrag.onDelta(mapper.priceAfterDrag(_rangeEndDrag.displayPrice(draft.rangeEnd!), dy), notifier.setRangeEnd),
              ),
              onDragEnd: () => setState(() => _rangeEndDrag.onEnd(notifier.setRangeEnd)),
            ),
          ),
        );
      }
      if (draft.rangeStart != null) {
        final displayPrice = _rangeStartDrag.displayPrice(draft.rangeStart!);
        widgets.add(
          positioned(
            displayPrice,
            DraggableChartLine(
              label: 'LOWER',
              priceText: displayPrice.toStringAsFixed(digits),
              color: tokens.brand,
              onDragDelta: (dy) => setState(
                () =>
                    _rangeStartDrag.onDelta(mapper.priceAfterDrag(_rangeStartDrag.displayPrice(draft.rangeStart!), dy), notifier.setRangeStart),
              ),
              onDragEnd: () => setState(() => _rangeStartDrag.onEnd(notifier.setRangeStart)),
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
              color: tokens.negative,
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
    // EXECUTE_ORDER.volume is a literal lot size on the EA side. Without a
    // sized breakdown there is no lot figure to send -- refuse rather than
    // fall back to anything else (this used to send the risk PERCENT as the
    // volume, so a 1% draft went out as 1.00 lot).
    if (breakdown == null || breakdown.lotSize <= 0) {
      setState(() => _submitError = 'Cannot size this order yet -- waiting for balance and symbol info.');
      return;
    }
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
            Text(
              'Lot size: ${breakdown.lotSize.toStringAsFixed(2)} '
              '(~${formatMoney(breakdown.cashAtRisk, ref.read(dashboardProvider).currency)} at risk)',
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Place Order')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final copy = planCopyFor(ref, sourceVolume: breakdown.lotSize, hasReferencePrice: true);
    if (!await confirmCopyPlan(context, copy, title: '${draft.side.wireValue} ${widget.symbol}')) return;
    if (!mounted) return;

    setState(() => _submitting = true);
    final orderId = notifier.submitOrder(
      symbol: widget.symbol,
      side: draft.side,
      volume: breakdown.lotSize,
      stopLoss: draft.stopLoss!,
      takeProfit: draft.takeProfit,
      price: draft.side == OrderSide.buy ? market.ask : market.bid,
      copy: copy,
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
    final copy = planCopyFor(ref, sourceRiskPercent: draft.riskPercent);
    if (!await confirmCopyPlan(context, copy, title: 'this grid')) return;
    if (!mounted) return;

    setState(() => _submitting = true);
    final deployId = notifier.deployStrategyXGrid(
      symbol: widget.symbol,
      direction: draft.side,
      rangeStart: draft.rangeStart!,
      rangeEnd: draft.rangeEnd!,
      gridLevels: draft.gridLevels,
      outerSL: draft.outerSL!,
      totalRiskPercent: draft.riskPercent,
      copy: copy,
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
    final distance = (reference - draft.stopLoss!).abs();
    if (distance <= 0) return null;
    try {
      // Ticks, not pips: tickValue is money per tickSize move (see
      // RiskCalculator.ticksForPriceDistance). Dividing by pipSize sized
      // orders ~10x too large on 3/5-digit symbols.
      final slTicks = RiskCalculator.ticksForPriceDistance(
        distance: distance,
        tickSize: symbolInfo.tickSize as double,
        point: symbolInfo.point as double,
      );
      final risk = RiskCalculator.calculateLotSize(
        accountValue: balance,
        riskPercent: draft.riskPercent,
        stopLossPoints: slTicks,
        tickValue: symbolInfo.tickValue,
        lotStep: symbolInfo.volumeStep,
        minLot: symbolInfo.volumeMin,
        maxLot: symbolInfo.volumeMax,
      );
      // The loss at the stop for the lot actually sent (after step flooring
      // and the broker min/max clamp), not the requested budget.
      final tickValue = symbolInfo.tickValue as double;
      return (cashAtRisk: slTicks * tickValue * risk.lotSize, lotSize: risk.lotSize);
    } catch (_) {
      return null;
    }
  }
}

/// Leading-edge throttle for one draggable line: the first delta of a
/// window commits immediately, subsequent deltas within [_interval] only
/// update the local optimistic [displayPrice] (so the line stays glued to
/// the finger), and the next delta after the window elapses commits again.
/// [onEnd] always flushes whatever the finger last touched, so lifting the
/// finger mid-window never leaves the committed draft stale.
class _ThrottledLineDrag {
  static const _interval = Duration(milliseconds: 50);

  double? _pending;
  DateTime? _lastCommit;

  double displayPrice(double committed) => _pending ?? committed;

  void onDelta(double newPrice, ValueChanged<double> commit) {
    _pending = newPrice;
    final now = DateTime.now();
    if (_lastCommit == null || now.difference(_lastCommit!) >= _interval) {
      _lastCommit = now;
      commit(newPrice);
    }
  }

  void onEnd(ValueChanged<double> commit) {
    if (_pending != null) commit(_pending!);
    _pending = null;
    _lastCommit = null;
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

