import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/execute_order.dart';
import 'chart_order_draft.dart';

/// Owns the on-chart order builder's draft -- which draggable lines exist
/// and where. Deliberately holds no reference to [dashboardProvider]: the
/// live balance/symbol/tick inputs it's combined with belong to whichever
/// symbol's chart is open, and are read where they're needed (the overlay
/// widget's build method), same pattern as strategy_x_grid_form.dart and
/// execution_tab.dart already use for their own risk/grid previews.
///
/// Scoped `autoDispose` and un-keyed: this app only ever has one chart
/// screen on top of the navigation stack at a time (Market Watch pushes a
/// single TradingViewChartScreen), so the draft naturally resets the next
/// time a chart is opened instead of leaking state between symbols.
class ChartOrderDraftNotifier extends StateNotifier<ChartOrderDraft> {
  ChartOrderDraftNotifier() : super(const ChartOrderDraft());

  void setStrategy(ChartTradeStrategy strategy) => state = state.copyWith(strategy: strategy);

  void setSide(OrderSide side) => state = state.copyWith(side: side);

  void setStopLoss(double price) => state = state.copyWith(stopLoss: price);

  void setTakeProfit(double? price) => state = state.copyWith(takeProfit: price);

  void setRangeStart(double price) => state = state.copyWith(rangeStart: price);

  void setRangeEnd(double price) => state = state.copyWith(rangeEnd: price);

  void setOuterSL(double? price) => state = state.copyWith(outerSL: price);

  void setGridLevels(int levels) => state = state.copyWith(gridLevels: levels);

  void setRiskPercent(double percent) => state = state.copyWith(riskPercent: percent);

  void setBroadcast(bool value) => state = state.copyWith(broadcast: value);

  /// Seeds the market-order lines the first time the overlay activates (or
  /// after a reset), a fixed pip distance either side of [referencePrice] --
  /// mirrors how strategy_x_grid_form.dart centers its range around mid.
  void seedMarketOrder({required double referencePrice, required double pipSize, required OrderSide side}) {
    if (state.stopLoss != null) return;
    final slDistance = pipSize * 50;
    final tpDistance = pipSize * 100;
    state = state.copyWith(
      side: side,
      stopLoss: side == OrderSide.buy ? referencePrice - slDistance : referencePrice + slDistance,
      takeProfit: side == OrderSide.buy ? referencePrice + tpDistance : referencePrice - tpDistance,
    );
  }

  /// Seeds the grid's two draggable bound lines around [referencePrice] the
  /// first time Grid mode is selected.
  void seedGrid({required double referencePrice, required double pipSize}) {
    if (state.rangeStart != null) return;
    final halfWidth = pipSize * 100;
    state = state.copyWith(rangeStart: referencePrice - halfWidth, rangeEnd: referencePrice + halfWidth);
  }

  /// Auto-Grid Suggestion (Phase 13 Smart Market Regime Detection): fills
  /// the grid's Upper/Lower Bound lines from the live ATR reading --
  /// Grid Step = atr * [atrMultiplier] (CLAUDE.md default 1.5), spanning
  /// the currently configured gridLevels evenly around [referencePrice] --
  /// instead of [seedGrid]'s fixed pip width. Overwrites whatever range is
  /// currently set (unlike [seedGrid], this is an explicit re-suggest
  /// action, not a one-time seed), so the on-chart lines visibly jump to
  /// the new bounds.
  void applyAtrGridSuggestion({required double atr, required double referencePrice, double atrMultiplier = 1.5}) {
    if (atr <= 0) return;
    final gridStep = atr * atrMultiplier;
    final halfWidth = gridStep * (state.gridLevels - 1) / 2;
    state = state.copyWith(rangeStart: referencePrice - halfWidth, rangeEnd: referencePrice + halfWidth);
  }

  /// Clears the draft back to a fresh order after a successful submit.
  void reset() => state = const ChartOrderDraft();
}

final chartOrderDraftProvider = StateNotifierProvider.autoDispose<ChartOrderDraftNotifier, ChartOrderDraft>(
  (ref) => ChartOrderDraftNotifier(),
);
