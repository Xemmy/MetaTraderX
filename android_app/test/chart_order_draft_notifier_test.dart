import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/grid_calculator.dart';
import 'package:android_app/features/activity/state/chart_order_draft.dart';
import 'package:android_app/features/activity/state/chart_order_draft_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ChartOrderDraftNotifier', () {
    test('starts with a fresh market-order draft', () {
      final notifier = ChartOrderDraftNotifier();
      expect(notifier.state.strategy, ChartTradeStrategy.marketOrder);
      expect(notifier.state.side, OrderSide.buy);
      expect(notifier.state.stopLoss, isNull);
      expect(notifier.state.takeProfit, isNull);
    });

    test('seedMarketOrder places SL below and TP above for a BUY', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.seedMarketOrder(referencePrice: 1.1000, pipSize: 0.0001, side: OrderSide.buy);

      expect(notifier.state.stopLoss, lessThan(1.1000));
      expect(notifier.state.takeProfit, greaterThan(1.1000));
    });

    test('seedMarketOrder places SL above and TP below for a SELL', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.seedMarketOrder(referencePrice: 1.1000, pipSize: 0.0001, side: OrderSide.sell);

      expect(notifier.state.stopLoss, greaterThan(1.1000));
      expect(notifier.state.takeProfit, lessThan(1.1000));
    });

    test('seedMarketOrder does not overwrite an already-dragged stop loss', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.seedMarketOrder(referencePrice: 1.1000, pipSize: 0.0001, side: OrderSide.buy);
      notifier.setStopLoss(1.0900);

      notifier.seedMarketOrder(referencePrice: 1.2000, pipSize: 0.0001, side: OrderSide.buy);

      expect(notifier.state.stopLoss, 1.0900);
    });

    // These bounds used to straddle the reference price. They no longer do:
    // a grid level on the wrong side of price can't rest as a pending limit
    // order (StrategyXGrid.mqh's SubmitGridLevel submits everything outside
    // one spread as a BUY_LIMIT/SELL_LIMIT), so the ladder is anchored at
    // price and extends only in the direction it trades -- the rule
    // strategy_x_grid_form.dart's _applyRangeAroundMid already followed.
    test('seedGrid anchors at the reference price and extends below it for a BUY', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.seedGrid(referencePrice: 1.1000, pipSize: 0.0001);

      expect(notifier.state.rangeStart, 1.1000);
      expect(notifier.state.rangeEnd, lessThan(1.1000));
    });

    test('seedGrid anchors at the reference price and extends above it for a SELL', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.setSide(OrderSide.sell);
      notifier.seedGrid(referencePrice: 1.1000, pipSize: 0.0001);

      expect(notifier.state.rangeStart, 1.1000);
      expect(notifier.state.rangeEnd, greaterThan(1.1000));
    });

    test('applyAtrGridSuggestion never puts a level on the wrong side of price', () {
      for (final side in OrderSide.values) {
        final notifier = ChartOrderDraftNotifier();
        notifier.setStrategy(ChartTradeStrategy.grid);
        notifier.setSide(side);
        notifier.applyAtrGridSuggestion(atr: 0.0012, referencePrice: 1.1000);

        final start = notifier.state.rangeStart!;
        final end = notifier.state.rangeEnd!;
        expect(start, 1.1000);
        if (side == OrderSide.buy) {
          expect(end, lessThan(1.1000));
        } else {
          expect(end, greaterThan(1.1000));
        }
      }
    });

    test('applyAtrGridSuggestion sets an outer SL that clears the whole range', () {
      for (final side in OrderSide.values) {
        final notifier = ChartOrderDraftNotifier();
        notifier.setStrategy(ChartTradeStrategy.grid);
        notifier.setSide(side);
        notifier.applyAtrGridSuggestion(atr: 0.0012, referencePrice: 1.1000);

        expect(
          validateGridOuterStopLoss(
            direction: side,
            outerStopLoss: notifier.state.outerSL!,
            rangeStart: notifier.state.rangeStart!,
            rangeEnd: notifier.state.rangeEnd!,
          ),
          isNull,
          reason: 'outer SL must be valid for every level of a $side grid',
        );
      }
    });

    test('applyAtrGridSuggestion spaces levels at atr * multiplier', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.setStrategy(ChartTradeStrategy.grid);
      notifier.setGridLevels(5);
      notifier.applyAtrGridSuggestion(atr: 0.0010, referencePrice: 1.1000, atrMultiplier: 1.5);

      // 5 levels => 4 gaps of atr * 1.5 each.
      final width = notifier.state.rangeStart! - notifier.state.rangeEnd!;
      expect(width, closeTo(0.0010 * 1.5 * 4, 1e-9));
    });

    // Flipping side has to mirror the range too, now that a range means
    // something directional. Leaving it put would strand every level and the
    // shared stop on the side the grid no longer trades.
    test('setSide mirrors an existing grid range and outer SL onto the new side', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.setStrategy(ChartTradeStrategy.grid);
      notifier.applyAtrGridSuggestion(atr: 0.0012, referencePrice: 1.1000);
      expect(notifier.state.rangeEnd, lessThan(1.1000));

      notifier.setSide(OrderSide.sell);

      expect(notifier.state.rangeStart, 1.1000);
      expect(notifier.state.rangeEnd, greaterThan(1.1000));
      expect(
        validateGridOuterStopLoss(
          direction: OrderSide.sell,
          outerStopLoss: notifier.state.outerSL!,
          rangeStart: notifier.state.rangeStart!,
          rangeEnd: notifier.state.rangeEnd!,
        ),
        isNull,
      );
    });

    test('setSide leaves a market-order draft alone', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.seedMarketOrder(referencePrice: 1.1000, pipSize: 0.0001, side: OrderSide.buy);
      final sl = notifier.state.stopLoss;

      notifier.setSide(OrderSide.sell);

      expect(notifier.state.side, OrderSide.sell);
      expect(notifier.state.stopLoss, sl);
    });

    test('dragging updates only the targeted line', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.seedMarketOrder(referencePrice: 1.1000, pipSize: 0.0001, side: OrderSide.buy);
      final originalTp = notifier.state.takeProfit;

      notifier.setStopLoss(1.0950);

      expect(notifier.state.stopLoss, 1.0950);
      expect(notifier.state.takeProfit, originalTp);
    });

    test('reset clears the draft back to a fresh market order', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.setStrategy(ChartTradeStrategy.grid);
      notifier.seedGrid(referencePrice: 1.1000, pipSize: 0.0001);
      notifier.setOuterSL(1.0800);

      notifier.reset();

      expect(notifier.state.strategy, ChartTradeStrategy.marketOrder);
      expect(notifier.state.rangeStart, isNull);
      expect(notifier.state.outerSL, isNull);
    });
  });
}
