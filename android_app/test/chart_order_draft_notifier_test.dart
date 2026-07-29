import 'package:android_app/core/models/execute_order.dart';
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

    test('seedGrid centers the two bounds symmetrically around the reference price', () {
      final notifier = ChartOrderDraftNotifier();
      notifier.seedGrid(referencePrice: 1.1000, pipSize: 0.0001);

      expect(notifier.state.rangeStart, lessThan(1.1000));
      expect(notifier.state.rangeEnd, greaterThan(1.1000));
      expect((1.1000 - notifier.state.rangeStart!) - (notifier.state.rangeEnd! - 1.1000), closeTo(0, 1e-9));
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
