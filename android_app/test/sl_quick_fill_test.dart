import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/sl_quick_fill.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('quickFillStopLoss', () {
    test('BUY stop sits below the bid, rounded away from the market', () {
      final sl = quickFillStopLoss(side: OrderSide.buy, bid: 1.08510, ask: 1.08520, percent: 1, digits: 5);
      // 1.08510 * 0.99 = 1.0742490 -> floored to 5 digits.
      expect(sl, closeTo(1.07424, 1e-9));
    });

    test('SELL stop sits above the ask, rounded away from the market', () {
      final sl = quickFillStopLoss(side: OrderSide.sell, bid: 1.08510, ask: 1.08520, percent: 1, digits: 5);
      // 1.08520 * 1.01 = 1.0960520 -> ceiled to 5 digits.
      expect(sl, closeTo(1.09606, 1e-9));
    });

    test('gold at 2 digits', () {
      expect(
        quickFillStopLoss(side: OrderSide.buy, bid: 2400.00, ask: 2400.30, percent: 0.5, digits: 2),
        closeTo(2388.00, 1e-9),
      );
      expect(
        quickFillStopLoss(side: OrderSide.sell, bid: 2400.00, ask: 2400.30, percent: 2, digits: 2),
        closeTo(2448.31, 1e-9),
      );
    });

    test('labels', () {
      expect(kSlQuickFillPercents.map(slQuickFillLabel), ['0.5%', '1%', '2%']);
    });
  });
}
