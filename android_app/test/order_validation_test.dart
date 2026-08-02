import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/order_validation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('stopLossPriceFromPoints / takeProfitPriceFromPoints', () {
    test('BUY: SL below ask, TP above ask', () {
      final sl = stopLossPriceFromPoints(side: OrderSide.buy, points: 200, point: 0.00001, bid: 1.10000, ask: 1.10010);
      final tp = takeProfitPriceFromPoints(side: OrderSide.buy, points: 200, point: 0.00001, bid: 1.10000, ask: 1.10010);

      expect(sl, closeTo(1.10010 - 0.002, 1e-9));
      expect(tp, closeTo(1.10010 + 0.002, 1e-9));
    });

    test('SELL: SL above bid, TP below bid', () {
      final sl = stopLossPriceFromPoints(side: OrderSide.sell, points: 200, point: 0.00001, bid: 1.10000, ask: 1.10010);
      final tp = takeProfitPriceFromPoints(side: OrderSide.sell, points: 200, point: 0.00001, bid: 1.10000, ask: 1.10010);

      expect(sl, closeTo(1.10000 + 0.002, 1e-9));
      expect(tp, closeTo(1.10000 - 0.002, 1e-9));
    });
  });

  group('validateStopLossPrice', () {
    const bid = 1.10000;
    const ask = 1.10010;

    test('rejects a non-positive price', () {
      expect(validateStopLossPrice(side: OrderSide.buy, stopLossPrice: 0, bid: bid, ask: ask), isNotNull);
      expect(validateStopLossPrice(side: OrderSide.buy, stopLossPrice: -1, bid: bid, ask: ask), isNotNull);
    });

    test('BUY: rejects a stop at or above ask (inverted stop)', () {
      expect(validateStopLossPrice(side: OrderSide.buy, stopLossPrice: ask, bid: bid, ask: ask), isNotNull);
      expect(validateStopLossPrice(side: OrderSide.buy, stopLossPrice: ask + 0.001, bid: bid, ask: ask), isNotNull);
    });

    test('BUY: accepts a stop below ask', () {
      expect(validateStopLossPrice(side: OrderSide.buy, stopLossPrice: bid - 0.001, bid: bid, ask: ask), isNull);
    });

    test('SELL: rejects a stop at or below bid (inverted stop)', () {
      expect(validateStopLossPrice(side: OrderSide.sell, stopLossPrice: bid, bid: bid, ask: ask), isNotNull);
      expect(validateStopLossPrice(side: OrderSide.sell, stopLossPrice: bid - 0.001, bid: bid, ask: ask), isNotNull);
    });

    test('SELL: accepts a stop above bid', () {
      expect(validateStopLossPrice(side: OrderSide.sell, stopLossPrice: ask + 0.001, bid: bid, ask: ask), isNull);
    });
  });

  group('validateTakeProfitPrice', () {
    const bid = 1.10000;
    const ask = 1.10010;

    test('null take profit is always valid (optional field)', () {
      expect(validateTakeProfitPrice(side: OrderSide.buy, takeProfitPrice: null, bid: bid, ask: ask), isNull);
    });

    test('BUY: rejects a target at or below ask', () {
      expect(validateTakeProfitPrice(side: OrderSide.buy, takeProfitPrice: ask, bid: bid, ask: ask), isNotNull);
    });

    test('BUY: accepts a target above ask', () {
      expect(validateTakeProfitPrice(side: OrderSide.buy, takeProfitPrice: ask + 0.001, bid: bid, ask: ask), isNull);
    });

    test('SELL: rejects a target at or above bid', () {
      expect(validateTakeProfitPrice(side: OrderSide.sell, takeProfitPrice: bid, bid: bid, ask: ask), isNotNull);
    });

    test('SELL: accepts a target below bid', () {
      expect(validateTakeProfitPrice(side: OrderSide.sell, takeProfitPrice: bid - 0.001, bid: bid, ask: ask), isNull);
    });
  });

  group('isExecutionRiskDangerous', () {
    // 5-digit symbol: pipSize = point * 10.
    const point = 0.00001;
    const pipSize = 0.0001;

    test('flags a stop loss tighter than the live spread', () {
      // 12-point spread = 1.2 pips; a 1-pip SL sits inside it.
      final result = isExecutionRiskDangerous(slPips: 1, spreadPoints: 12, point: point, pipSize: pipSize);
      expect(result, isTrue);
    });

    test('allows a stop loss comfortably beyond the live spread', () {
      final result = isExecutionRiskDangerous(slPips: 20, spreadPoints: 12, point: point, pipSize: pipSize);
      expect(result, isFalse);
    });

    test('flags a dangerously wide spread even with a generous SL', () {
      // 40-point spread = 4 pips, past the 3-pip default danger threshold.
      final result = isExecutionRiskDangerous(slPips: 20, spreadPoints: 40, point: point, pipSize: pipSize);
      expect(result, isTrue);
    });

    test('treats a zero/unset SL as not (yet) dangerous on its own', () {
      final result = isExecutionRiskDangerous(slPips: 0, spreadPoints: 12, point: point, pipSize: pipSize);
      expect(result, isFalse);
    });
  });
}
