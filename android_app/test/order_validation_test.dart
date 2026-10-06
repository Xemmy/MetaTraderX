import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/order_validation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('money based SL/TP', () {
    // EURUSD-like: 1 lot, tickSize 0.00001, tickValue 1.0 => $100000 per 1.0 move.
    test('distance = money / (lots * tickValue / tickSize)', () {
      expect(priceDistanceFromMoney(money: 50, lots: 0.5, tickValue: 1, tickSize: 0.00001)!, closeTo(0.001, 1e-9));
    });

    test('BUY: SL below ask, TP above ask; SELL mirrors off bid', () {
      double? sl(OrderSide s) =>
          stopLossPriceFromMoney(side: s, money: 100, lots: 1, tickValue: 1, tickSize: 0.00001, bid: 1.1, ask: 1.1001);
      double? tp(OrderSide s) => takeProfitPriceFromMoney(
        side: s,
        money: 100,
        lots: 1,
        tickValue: 1,
        tickSize: 0.00001,
        bid: 1.1,
        ask: 1.1001,
      );
      expect(sl(OrderSide.buy), closeTo(1.1001 - 0.001, 1e-9));
      expect(tp(OrderSide.buy), closeTo(1.1001 + 0.001, 1e-9));
      expect(sl(OrderSide.sell), closeTo(1.1 + 0.001, 1e-9));
      expect(tp(OrderSide.sell), closeTo(1.1 - 0.001, 1e-9));
    });

    test('never rounds below one tick', () {
      expect(priceDistanceFromMoney(money: 0.0001, lots: 1, tickValue: 1, tickSize: 0.00001)!, closeTo(0.00001, 1e-12));
    });

    test('returns null for unusable inputs', () {
      expect(priceDistanceFromMoney(money: 0, lots: 1, tickValue: 1, tickSize: 0.00001), isNull);
      expect(priceDistanceFromMoney(money: 10, lots: 0, tickValue: 1, tickSize: 0.00001), isNull);
      expect(priceDistanceFromMoney(money: 10, lots: 1, tickValue: 0, tickSize: 0.00001), isNull);
      expect(priceDistanceFromMoney(money: 10, lots: 1, tickValue: 1, tickSize: 0), isNull);
    });
  });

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

  group('describeExecutionRisk', () {
    // 5-digit symbol: pipSize = point * 10.
    const point = 0.00001;
    const pipSize = 0.0001;

    test('flags a stop loss tighter than the live spread, with a reason', () {
      // 12-point spread = 1.2 pips; a 1-pip SL sits inside it.
      final result = describeExecutionRisk(slPips: 1, spreadPoints: 12, point: point, pipSize: pipSize);
      expect(result, isNotNull);
      expect(result, contains('1.2'));
    });

    test('allows a stop loss comfortably beyond the live spread', () {
      final result = describeExecutionRisk(slPips: 20, spreadPoints: 12, point: point, pipSize: pipSize);
      expect(result, isNull);
    });

    test('flags a dangerously wide spread even with a generous SL, with a reason', () {
      // 40-point spread = 4 pips, past the 3-pip default threshold.
      final result = describeExecutionRisk(slPips: 20, spreadPoints: 40, point: point, pipSize: pipSize);
      expect(result, isNotNull);
      expect(result, contains('4.0'));
    });

    test('treats a zero/unset SL as not (yet) worth flagging on its own', () {
      final result = describeExecutionRisk(slPips: 0, spreadPoints: 12, point: point, pipSize: pipSize);
      expect(result, isNull);
    });

    test('never signals danger via a boolean -- callers must not disable execution on this', () {
      // Regression guard for the bug this replaced: describeExecutionRisk
      // returns a String? (a reason to show), never a bool a caller could
      // wire straight into a button's `enabled` gate the way the old
      // isExecutionRiskDangerous flag was.
      final wideSpread = describeExecutionRisk(slPips: 20, spreadPoints: 40, point: point, pipSize: pipSize);
      expect(wideSpread, isA<String>());
    });
  });

  group('pipsToPoints', () {
    test('converts pips to points on a 5-digit symbol (10 points per pip)', () {
      // Regression guard: the old Cumulative Risk Preview fed pips straight
      // into a points*tickValue formula, understating risk 10x on 5-digit
      // symbols. 10 pips must resolve to 100 points here.
      const point = 0.00001;
      const pipSize = 0.0001;
      expect(pipsToPoints(pips: 10, pipSize: pipSize, point: point), closeTo(100, 1e-9));
    });

    test('is a no-op on a 2-digit symbol (1 point per pip)', () {
      const point = 0.01;
      const pipSize = 0.01;
      expect(pipsToPoints(pips: 10, pipSize: pipSize, point: point), closeTo(10, 1e-9));
    });

    test('falls back to the raw pip count when point is zero/unset', () {
      expect(pipsToPoints(pips: 10, pipSize: 0.0001, point: 0), 10);
    });
  });

  group('pipsFromStopLossPrice', () {
    // 5-digit EURUSD: pipSize 0.0001, market 1.08500 / 1.08520.
    const pipSize = 0.0001;
    const bid = 1.08500;
    const ask = 1.08520;

    test('a price below the market reads as a BUY stop', () {
      final r = pipsFromStopLossPrice(price: 1.08320, pipSize: pipSize, bid: bid, ask: ask);
      expect(r, isNotNull);
      expect(r!.side, OrderSide.buy);
      expect(r.pips, closeTo(20, 1e-9));
    });

    test('a price above the market reads as a SELL stop', () {
      final r = pipsFromStopLossPrice(price: 1.08700, pipSize: pipSize, bid: bid, ask: ask);
      expect(r, isNotNull);
      expect(r!.side, OrderSide.sell);
      expect(r.pips, closeTo(20, 1e-9));
    });

    test('round-trips exactly against stopLossPriceFromPoints for both sides', () {
      for (final side in OrderSide.values) {
        final price = stopLossPriceFromPoints(side: side, points: 35, point: pipSize, bid: bid, ask: ask);
        final back = pipsFromStopLossPrice(price: price, pipSize: pipSize, bid: bid, ask: ask);
        expect(back, isNotNull, reason: '\$side');
        expect(back!.side, side, reason: '\$side');
        expect(back.pips, closeTo(35, 1e-9), reason: '\$side');
      }
    });

    test('works on a 3-digit JPY-style symbol (pipSize 0.01)', () {
      final r = pipsFromStopLossPrice(price: 156.800, pipSize: 0.01, bid: 157.000, ask: 157.020);
      expect(r, isNotNull);
      expect(r!.side, OrderSide.buy);
      expect(r.pips, closeTo(22, 1e-9));
    });

    test('rejects a non-positive price and an unset pip size', () {
      expect(pipsFromStopLossPrice(price: 0, pipSize: pipSize, bid: bid, ask: ask), isNull);
      expect(pipsFromStopLossPrice(price: -1.5, pipSize: pipSize, bid: bid, ask: ask), isNull);
      expect(pipsFromStopLossPrice(price: 1.08320, pipSize: 0, bid: bid, ask: ask), isNull);
    });
  });

  group('pipsFromTakeProfitPrice', () {
    const pipSize = 0.0001;
    const bid = 1.08500;
    const ask = 1.08520;

    test('a price above the market reads as a BUY target', () {
      final r = pipsFromTakeProfitPrice(price: 1.08800, pipSize: pipSize, bid: bid, ask: ask);
      expect(r, isNotNull);
      expect(r!.side, OrderSide.buy);
      expect(r.pips, closeTo(28, 1e-9));
    });

    test('a price below the market reads as a SELL target', () {
      final r = pipsFromTakeProfitPrice(price: 1.08300, pipSize: pipSize, bid: bid, ask: ask);
      expect(r, isNotNull);
      expect(r!.side, OrderSide.sell);
      expect(r.pips, closeTo(20, 1e-9));
    });

    test('round-trips exactly against takeProfitPriceFromPoints for both sides', () {
      for (final side in OrderSide.values) {
        final price = takeProfitPriceFromPoints(side: side, points: 42, point: pipSize, bid: bid, ask: ask);
        final back = pipsFromTakeProfitPrice(price: price, pipSize: pipSize, bid: bid, ask: ask);
        expect(back, isNotNull, reason: '\$side');
        expect(back!.side, side, reason: '\$side');
        expect(back.pips, closeTo(42, 1e-9), reason: '\$side');
      }
    });

    test('rejects a target resting inside the spread (neither side is possible)', () {
      // Unlike a stop, a TP between bid and ask is genuinely ambiguous
      // rather than merely tight, so there is no distance to report.
      expect(pipsFromTakeProfitPrice(price: 1.08510, pipSize: pipSize, bid: bid, ask: ask), isNull);
    });

    test('rejects a non-positive price and an unset pip size', () {
      expect(pipsFromTakeProfitPrice(price: 0, pipSize: pipSize, bid: bid, ask: ask), isNull);
      expect(pipsFromTakeProfitPrice(price: 1.08800, pipSize: 0, bid: bid, ask: ask), isNull);
    });
  });
}
