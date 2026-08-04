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

  /// Flips the order side -- and, for a grid, mirrors the range and outer SL
  /// onto the new side.
  ///
  /// The mirroring matters because a grid's bounds are anchored at price and
  /// extend one way only (see [seedGrid]). Without it, flipping BUY to SELL
  /// would leave every level and the shared stop stranded on the side the
  /// grid no longer trades -- valid before this class anchored its ranges,
  /// meaningless now. [rangeStart] is the anchor, so mirroring is a
  /// reflection of the far edge and the stop about it.
  void setSide(OrderSide side) {
    if (side == state.side) return;

    final start = state.rangeStart;
    final end = state.rangeEnd;
    if (state.strategy != ChartTradeStrategy.grid || start == null || end == null) {
      state = state.copyWith(side: side);
      return;
    }

    final outerSL = state.outerSL;
    state = state.copyWith(
      side: side,
      rangeEnd: start - (end - start),
      outerSL: outerSL == null ? null : start - (outerSL - start),
    );
  }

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

  /// Seeds the grid's two draggable bound lines the first time Grid mode is
  /// selected: anchored at [referencePrice] and extending a fixed pip width
  /// in whichever direction the grid actually trades -- below price for a
  /// BUY, above it for a SELL.
  ///
  /// Never straddling, for the same reason strategy_x_grid_form.dart's
  /// `_applyRangeAroundMid` doesn't: a grid level on the wrong side of price
  /// can't rest as a pending limit order (StrategyXGrid.mqh's SubmitGridLevel
  /// submits everything outside one spread as a BUY_LIMIT/SELL_LIMIT, which
  /// the broker rejects on the wrong side).
  void seedGrid({required double referencePrice, required double pipSize}) {
    if (state.rangeStart != null) return;
    final width = pipSize * 200;
    final far = state.side == OrderSide.buy ? referencePrice - width : referencePrice + width;
    state = state.copyWith(rangeStart: referencePrice, rangeEnd: far);
  }

  /// Auto-Grid Suggestion (Phase 13 Smart Market Regime Detection): fills
  /// the grid's bound lines from the live ATR reading -- Grid Step = atr *
  /// [atrMultiplier] (CLAUDE.md default 1.5), spanning the currently
  /// configured gridLevels -- instead of [seedGrid]'s fixed pip width.
  /// Overwrites whatever range is currently set (unlike [seedGrid], this is
  /// an explicit re-suggest action, not a one-time seed), so the on-chart
  /// lines visibly jump to the new bounds.
  ///
  /// Anchored at [referencePrice] and extended on the trading side only,
  /// same rule as [seedGrid] -- an earlier version of this method centred
  /// the range on price, which put roughly half of a BUY grid's levels above
  /// the ask where they can only be submitted as BUY_LIMITs the broker
  /// rejects.
  ///
  /// Also sets the Outer SL, [slAtrMultiplier] * ATR beyond the far edge, so
  /// one tap produces a range and a stop that already clears every level
  /// (grid_calculator.dart's validateGridOuterStopLoss).
  void applyAtrGridSuggestion({
    required double atr,
    required double referencePrice,
    double atrMultiplier = 1.5,
    double slAtrMultiplier = 2.0,
  }) {
    if (atr <= 0) return;
    final gridStep = atr * atrMultiplier;
    final width = gridStep * (state.gridLevels - 1);
    final isBuy = state.side == OrderSide.buy;
    final far = isBuy ? referencePrice - width : referencePrice + width;
    final slOffset = atr * slAtrMultiplier;
    state = state.copyWith(
      rangeStart: referencePrice,
      rangeEnd: far,
      outerSL: isBuy ? far - slOffset : far + slOffset,
    );
  }

  /// Clears the draft back to a fresh order after a successful submit.
  void reset() => state = const ChartOrderDraft();
}

final chartOrderDraftProvider = StateNotifierProvider.autoDispose<ChartOrderDraftNotifier, ChartOrderDraft>(
  (ref) => ChartOrderDraftNotifier(),
);
