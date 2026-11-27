import 'package:android_app/core/utils/trade_zone_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('quickFillRange', () {
    test('a Buy zone sits below the ask, rounded away from the market', () {
      final r = quickFillRange(isBuy: true, bid: 2338.02, ask: 2338.12, percent: 1, digits: 2);
      expect(r.upper, 2314.73);
      expect(r.lower, 2303.03);
    });

    test('a Sell zone sits above the bid, rounded away from the market', () {
      final r = quickFillRange(isBuy: false, bid: 2338.02, ask: 2338.12, percent: 1, digits: 2);
      expect(r.lower, 2361.41);
      expect(r.upper, 2373.11);
    });

    test('a wider chip puts the zone further away', () {
      final near = quickFillRange(isBuy: true, bid: 100, ask: 100, percent: 0.5, digits: 2);
      final far = quickFillRange(isBuy: true, bid: 100, ask: 100, percent: 2, digits: 2);
      expect(far.upper, lessThan(near.upper));
    });
  });

  group('defaultStopLoss', () {
    test('goes a quarter of the width beyond the far edge, away from the zone', () {
      expect(defaultStopLoss(isBuy: true, lower: 2303.03, upper: 2314.73, digits: 2), 2300.10);
      expect(defaultStopLoss(isBuy: false, lower: 2361.41, upper: 2373.11, digits: 2), 2376.04);
    });
  });

  group('takeProfitForMultiple (Scalp Small / Mid / Big)', () {
    test('measures 1R / 2R / 3R from the near edge to the stop', () {
      double tp(double m) => takeProfitForMultiple(isBuy: true, lower: 2303.03, upper: 2314.73, stopLoss: 2300.10, multiple: m, digits: 2)!;
      expect(tp(1), 2329.36);
      expect(tp(2), 2343.99);
      expect(tp(3), 2358.62);
    });

    test('mirrors for a Sell zone', () {
      final tp = takeProfitForMultiple(isBuy: false, lower: 2360, upper: 2370, stopLoss: 2372.5, multiple: 2, digits: 2);
      expect(tp, 2335.0);
    });

    test('is null when there is nothing to measure', () {
      expect(takeProfitForMultiple(isBuy: true, lower: 2310, upper: 2320, stopLoss: 2320, multiple: 2, digits: 2), isNull);
    });

    test('the three presets are 1R, 2R and 3R in that order', () {
      expect([for (final p in kZoneTpPresets) p.multiple], [1.0, 2.0, 3.0]);
      expect(kZoneTpPresets.first.label, 'Scalp Small');
    });
  });

  group('validateZone', () {
    String? check({bool buy = true, double? lower = 2310, double? upper = 2320, double? sl = 2307.5, double? tp = 2345, double? bid = 2338, double? ask = 2338.1}) =>
        validateZone(isBuy: buy, lower: lower, upper: upper, stopLoss: sl, takeProfit: tp, bid: bid, ask: ask);

    test('accepts a valid Buy and Sell zone', () {
      expect(check(), isNull);
      expect(check(buy: false, lower: 2360, upper: 2370, sl: 2372.5, tp: 2335), isNull);
    });

    test('needs a range, a stop and a take profit', () {
      expect(check(lower: null), isNotNull);
      expect(check(sl: null), isNotNull);
      expect(check(tp: null), isNotNull);
      expect(check(upper: 2310), contains('top price'));
    });

    test('puts the stop strictly beyond the far edge', () {
      expect(check(sl: 2310), contains('below 2310'));
      expect(check(sl: 2309.99), isNull);
      expect(check(buy: false, lower: 2360, upper: 2370, sl: 2370, tp: 2335), contains('above 2370'));
    });

    test('puts the take profit beyond the near edge', () {
      expect(check(tp: 2320), contains('above 2320'));
      expect(check(buy: false, lower: 2360, upper: 2370, sl: 2372.5, tp: 2360), contains('below 2360'));
    });

    test('refuses a zone the market is already inside, and skips that check with no quote', () {
      expect(check(ask: 2319), contains('inside or below'));
      expect(check(buy: false, lower: 2360, upper: 2370, sl: 2372.5, tp: 2335, bid: 2361), contains('inside or above'));
      expect(check(bid: null, ask: null), isNull);
    });
  });

  group('planZoneLadder', () {
    ZoneLadderPlan plan({bool buy = true, double lower = 2310, double upper = 2320, double sl = 2307.5, int n = 3, double balance = 10000, double risk = 1, double cap = 0}) {
      return planZoneLadder(
        isBuy: buy,
        lower: lower,
        upper: upper,
        stopLoss: sl,
        tranches: n,
        balance: balance,
        riskPercent: risk,
        moneyPerPriceUnit: 100,
        volumeStep: 0.01,
        volumeMin: 0.01,
        volumeMax: 100,
        lotCap: cap,
        digits: 2,
      );
    }

    test('spaces the limits from the near edge and floors each lot to the step', () {
      final p = plan();
      expect(p.issue, isNull);
      expect(p.legs.map((l) => l.price).toList(), [2320.0, 2316.67, 2313.33]);
      expect(p.legs.map((l) => l.lots).toList(), [0.02, 0.03, 0.05]);
    });

    test('never risks more than the budget (floor, not round)', () {
      final p = plan();
      expect(p.budget, 100);
      expect(p.totalRisk, lessThanOrEqualTo(p.budget));
      expect(p.totalRisk, closeTo(81.66, 0.01));
    });

    test('a deeper leg is larger, because its stop is closer', () {
      final p = plan();
      expect(p.legs.last.lots, greaterThan(p.legs.first.lots));
    });

    test('a Sell zone mirrors a Buy zone', () {
      final buy = plan();
      final sell = plan(buy: false, lower: 2360, upper: 2370, sl: 2372.5);
      expect(sell.legs.map((l) => l.lots).toList(), buy.legs.map((l) => l.lots).toList());
      expect(sell.legs.first.price, 2360.0);
    });

    test('a leg under the broker minimum refuses the whole ladder (never trimmed)', () {
      final p = plan(balance: 100);
      expect(p.issue, contains('below the broker minimum'));
    });

    test('the lot cap bounds every leg', () {
      final p = plan(cap: 0.02);
      expect(p.legs.every((l) => l.lots <= 0.02), isTrue);
    });

    test('a stop on the wrong side of a leg is an issue', () {
      expect(plan(sl: 2315).issue, contains('wrong side'));
    });

    test('says so when it cannot size yet', () {
      expect(plan(balance: 0).issue, isNotNull);
    });
  });
}
