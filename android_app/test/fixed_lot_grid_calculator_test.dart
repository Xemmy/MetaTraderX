import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/core/utils/fixed_lot_grid_calculator.dart';

/// The Telegram-signal grid: "Gold buy now 3607-3602, SL 3594", 0.05 lots per
/// order on a 1,000 balance. 1 lot of gold = 100 oz, so 0.05 lot = 5 per 1.00.
const _gold = SymbolInfo(
  name: 'XAUUSD',
  digits: 2,
  point: 0.01,
  tickValue: 1.0,
  tickSize: 0.01,
  volumeMin: 0.01,
  volumeMax: 100,
  volumeStep: 0.01,
  spreadPoints: 20,
  contractSize: 100,
);

FixedLotGridInput _signal({
  double risk = 50,
  double lot = 0.05,
  double sl = 3594,
  double stopOut = 50,
  int leverage = 1000,
  int tpParts = 4,
  double bid = 3620,
  double ask = 3620.2,
  double balance = 1000,
}) => FixedLotGridInput(
  side: OrderSide.buy,
  rangeStart: 3607,
  rangeEnd: 3602,
  slPrice: sl,
  lotPerLevel: lot,
  riskPercent: risk,
  balance: balance,
  equity: balance,
  freeMargin: balance,
  leverage: leverage,
  bid: bid,
  ask: ask,
  symbol: _gold,
  tpParts: tpParts,
  stopOutLevel: stopOut,
);

void main() {
  group('computeFixedLotGrid: the signal examples', () {
    test('Half (50%) fits 9 orders of 0.05, losing 472.50 at the stop', () {
      final plan = computeFixedLotGrid(_signal(risk: 50)).plan!;
      expect(plan.gridLevels, 9);
      expect(plan.totalLots, closeTo(0.45, 1e-9));
      // 472.60, not 472.50: levels snap to the 0.01 tick (3602.625 -> 3602.63).
      expect(plan.lossAtSl, closeTo(472.5, 0.2));
      expect(plan.effectiveRiskPercent, closeTo(47.25, 0.02));
      expect(plan.limitedBy, FixedLotGridLimit.risk);
      expect(plan.partCounts, [2, 2, 2, 3]);
    });

    test('15% fits 2 orders', () {
      final plan = computeFixedLotGrid(_signal(risk: 15)).plan!;
      expect(plan.gridLevels, 2);
      expect(plan.lossAtSl, closeTo(105, 0.01));
    });

    test('5% fits none: a single order already loses more', () {
      expect(computeFixedLotGrid(_signal(risk: 5)).error, FixedLotGridError.tooFew);
    });

    test('Full (100%) with no broker stop-out fits 19 orders, split 4/4/4/7', () {
      final plan = computeFixedLotGrid(_signal(risk: 100, stopOut: 0)).plan!;
      expect(plan.gridLevels, 19);
      expect(plan.lossAtSl, closeTo(997.5, 0.3));
      expect(plan.partCounts, [4, 4, 4, 7]);
    });

    test('Full (100%) stops at 16 when a 50% stop-out would close the account before the stop', () {
      final plan = computeFixedLotGrid(_signal(risk: 100, stopOut: 50)).plan!;
      expect(plan.gridLevels, 16);
      expect(plan.limitedBy, FixedLotGridLimit.stopOut);
      // At the stop, equity still covers the stop-out: 1000 - loss > 50% of margin.
      expect(1000 - plan.lossAtSl, greaterThan(0.5 * plan.marginAllFilled));
    });

    test('moving the stop further away fits fewer orders (signal SL 3597 vs 3594)', () {
      final near = computeFixedLotGrid(_signal(risk: 50, sl: 3597)).plan!;
      final far = computeFixedLotGrid(_signal(risk: 50, sl: 3594)).plan!;
      expect(near.gridLevels, 13);
      expect(far.gridLevels, lessThan(near.gridLevels));
    });
  });

  group('computeFixedLotGrid: levels and market entry', () {
    test('places levels ascending from the low edge, both edges included', () {
      final plan = computeFixedLotGrid(_signal(risk: 15)).plan!;
      expect(plan.levels, [3602.0, 3607.0]);
    });

    test('measures the level at market from the live ask, as the EA enters it there', () {
      // The ask sits on the range top, so that order enters at 3607.20 not 3607.
      final atMarket = computeFixedLotGrid(_signal(risk: 15, bid: 3607.0, ask: 3607.2)).plan!;
      expect(atMarket.lossAtSl, closeTo(106, 0.01));
    });

    test('three parts split thirds', () {
      final plan = computeFixedLotGrid(_signal(risk: 50, tpParts: 3)).plan!;
      expect(plan.partCounts, [3, 3, 3]);
    });
  });

  group('computeFixedLotGrid: refusals', () {
    test('a stop inside or above a BUY range', () {
      expect(computeFixedLotGrid(_signal(sl: 3603)).error, FixedLotGridError.slWrongSide);
      expect(computeFixedLotGrid(_signal(sl: 3610)).error, FixedLotGridError.slWrongSide);
    });

    test('a lot off the volume step, under the minimum or over 1', () {
      expect(computeFixedLotGrid(_signal(lot: 0.055)).error, FixedLotGridError.invalidLot);
      expect(computeFixedLotGrid(_signal(lot: 0.005)).error, FixedLotGridError.invalidLot);
      expect(computeFixedLotGrid(_signal(lot: 1.5)).error, FixedLotGridError.invalidLot);
    });

    test('missing account data', () {
      expect(computeFixedLotGrid(_signal(balance: 0)).error, FixedLotGridError.missingData);
    });
  });

  group('isValidFixedLot', () {
    test('accepts whole steps within the broker bounds', () {
      expect(isValidFixedLot(0.05, _gold), isTrue);
      expect(isValidFixedLot(1.0, _gold), isTrue);
      expect(isValidFixedLot(0.07, _gold), isTrue);
    });
  });
}
