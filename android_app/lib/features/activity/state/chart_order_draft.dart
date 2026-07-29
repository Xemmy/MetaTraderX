import '../../../core/models/execute_order.dart';

/// Which interactive chart layout is active: a single Entry/SL/TP order,
/// or a Strategy X Upper/Lower Bound range (CLAUDE.md "Lot Splitting" vs
/// "Strategy X Grid").
enum ChartTradeStrategy { marketOrder, grid }

/// Sentinel for [ChartOrderDraft.copyWith] to tell "no value passed" apart
/// from "explicitly clear this to null".
const Object _unset = Object();

/// Draft state for the on-chart order builder: the draggable line prices
/// plus the handful of inputs (risk %, grid levels, outer SL) that aren't
/// practical to drag on a phone screen. Immutable -- the notifier always
/// replaces it wholesale so the overlay can diff cheaply in build().
class ChartOrderDraft {
  const ChartOrderDraft({
    this.strategy = ChartTradeStrategy.marketOrder,
    this.side = OrderSide.buy,
    this.stopLoss,
    this.takeProfit,
    this.rangeStart,
    this.rangeEnd,
    this.outerSL,
    this.gridLevels = 5,
    this.riskPercent = 1.0,
    this.broadcast = false,
  });

  final ChartTradeStrategy strategy;

  /// Order side for [ChartTradeStrategy.marketOrder]; grid direction for
  /// [ChartTradeStrategy.grid] (every leg shares one direction -- see
  /// grid_calculator.dart's validateGridOuterStopLoss).
  final OrderSide side;

  /// Market order draft -- both draggable lines. Null until seeded from a
  /// live price when the overlay first activates.
  final double? stopLoss;
  final double? takeProfit;

  /// Grid draft -- the two draggable parallel lines the user asked for.
  final double? rangeStart;
  final double? rangeEnd;

  /// Not draggable (there is no third line for it) -- set via the compact
  /// control panel, same as strategy_x_grid_form.dart's Outer SL field.
  final double? outerSL;
  final int gridLevels;

  final double riskPercent;
  final bool broadcast;

  ChartOrderDraft copyWith({
    ChartTradeStrategy? strategy,
    OrderSide? side,
    Object? stopLoss = _unset,
    Object? takeProfit = _unset,
    Object? rangeStart = _unset,
    Object? rangeEnd = _unset,
    Object? outerSL = _unset,
    int? gridLevels,
    double? riskPercent,
    bool? broadcast,
  }) {
    return ChartOrderDraft(
      strategy: strategy ?? this.strategy,
      side: side ?? this.side,
      stopLoss: identical(stopLoss, _unset) ? this.stopLoss : stopLoss as double?,
      takeProfit: identical(takeProfit, _unset) ? this.takeProfit : takeProfit as double?,
      rangeStart: identical(rangeStart, _unset) ? this.rangeStart : rangeStart as double?,
      rangeEnd: identical(rangeEnd, _unset) ? this.rangeEnd : rangeEnd as double?,
      outerSL: identical(outerSL, _unset) ? this.outerSL : outerSL as double?,
      gridLevels: gridLevels ?? this.gridLevels,
      riskPercent: riskPercent ?? this.riskPercent,
      broadcast: broadcast ?? this.broadcast,
    );
  }
}
