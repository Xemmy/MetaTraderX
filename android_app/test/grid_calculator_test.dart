import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/grid_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  _gridRangeSideTests();
  group('validateGridOuterStopLoss', () {
    test('rejects a non-positive stop loss', () {
      expect(
        validateGridOuterStopLoss(direction: OrderSide.buy, outerStopLoss: 0, rangeStart: 1.0, rangeEnd: 1.1),
        isNotNull,
      );
    });

    test('BUY: accepts a stop below the entire range', () {
      expect(
        validateGridOuterStopLoss(direction: OrderSide.buy, outerStopLoss: 0.99, rangeStart: 1.0, rangeEnd: 1.1),
        isNull,
      );
    });

    test('BUY: rejects a stop at or above the low end of the range (would be invalid for the upper legs too)', () {
      expect(
        validateGridOuterStopLoss(direction: OrderSide.buy, outerStopLoss: 1.0, rangeStart: 1.0, rangeEnd: 1.1),
        isNotNull,
      );
      expect(
        validateGridOuterStopLoss(direction: OrderSide.buy, outerStopLoss: 1.05, rangeStart: 1.0, rangeEnd: 1.1),
        isNotNull,
      );
    });

    test('SELL: accepts a stop above the entire range', () {
      expect(
        validateGridOuterStopLoss(direction: OrderSide.sell, outerStopLoss: 1.11, rangeStart: 1.0, rangeEnd: 1.1),
        isNull,
      );
    });

    test('SELL: rejects a stop at or below the high end of the range', () {
      expect(
        validateGridOuterStopLoss(direction: OrderSide.sell, outerStopLoss: 1.1, rangeStart: 1.0, rangeEnd: 1.1),
        isNotNull,
      );
      expect(
        validateGridOuterStopLoss(direction: OrderSide.sell, outerStopLoss: 1.05, rangeStart: 1.0, rangeEnd: 1.1),
        isNotNull,
      );
    });

    test('range order does not matter', () {
      expect(
        validateGridOuterStopLoss(direction: OrderSide.buy, outerStopLoss: 0.99, rangeStart: 1.1, rangeEnd: 1.0),
        isNull,
      );
    });
  });

  group('calculateGridPlan', () {
    test('splits total risk evenly by dollar amount across levels, not lots', () {
      // $10,000 balance, 2% risk = $200 total, split across 4 levels = $50/level.
      final plan = calculateGridPlan(
        balance: 10000,
        totalRiskPercent: 2.0,
        rangeStart: 1.1000,
        rangeEnd: 1.1030,
        gridLevels: 4,
        outerStopLoss: 1.0900,
        tickValue: 1.0,
        tickSize: 0.00001,
      );

      expect(plan.totalRiskMoney, 200.0);
      expect(plan.riskPerLevelMoney, 50.0);
      expect(plan.levels, hasLength(4));
      expect(plan.skippedLevels, 0);

      // Levels closer to the shared SL are further from it in this case (BUY
      // grid, SL below everything) -- the level nearest the SL (rangeStart)
      // has the *smallest* distance, so it gets the *largest* lot size for
      // the same $50 risk.
      final distances = plan.levels.map((l) => (l.price - 1.0900).abs()).toList();
      for (var i = 0; i < plan.levels.length - 1; i++) {
        expect(distances[i], lessThan(distances[i + 1]));
        expect(plan.levels[i].lots, greaterThanOrEqualTo(plan.levels[i + 1].lots));
      }
    });

    test('levels are evenly spaced across the range regardless of start/end order', () {
      final plan = calculateGridPlan(
        balance: 10000,
        totalRiskPercent: 5.0,
        rangeStart: 1.1030,
        rangeEnd: 1.1000,
        gridLevels: 4,
        outerStopLoss: 1.0900,
        tickValue: 1.0,
        tickSize: 0.00001,
      );

      final prices = plan.levels.map((l) => l.price).toList()..sort();
      expect(prices.first, closeTo(1.1000, 1e-9));
      expect(prices.last, closeTo(1.1030, 1e-9));
    });

    test('skips levels whose lot size would round below the broker minimum', () {
      // Tiny risk budget -> every level rounds to 0 lots.
      final plan = calculateGridPlan(
        balance: 100,
        totalRiskPercent: 0.1,
        rangeStart: 1.1000,
        rangeEnd: 1.1030,
        gridLevels: 3,
        outerStopLoss: 1.0000,
        tickValue: 1.0,
        tickSize: 0.00001,
        minLot: 0.01,
      );

      expect(plan.levels, isEmpty);
      expect(plan.skippedLevels, 3);
      expect(plan.totalLots, 0);
    });

    test('rejects invalid inputs', () {
      expect(
        () => calculateGridPlan(
          balance: 0,
          totalRiskPercent: 1,
          rangeStart: 1,
          rangeEnd: 1.1,
          gridLevels: 3,
          outerStopLoss: 0.9,
          tickValue: 1,
          tickSize: 0.00001,
        ),
        throwsArgumentError,
      );
      expect(
        () => calculateGridPlan(
          balance: 1000,
          totalRiskPercent: 1,
          rangeStart: 1,
          rangeEnd: 1.1,
          gridLevels: 1,
          outerStopLoss: 0.9,
          tickValue: 1,
          tickSize: 0.00001,
        ),
        throwsArgumentError,
      );
      expect(
        () => calculateGridPlan(
          balance: 1000,
          totalRiskPercent: 1,
          rangeStart: 1.1,
          rangeEnd: 1.1,
          gridLevels: 3,
          outerStopLoss: 0.9,
          tickValue: 1,
          tickSize: 0.00001,
        ),
        throwsArgumentError,
      );
    });
  });

  group('gridBucketForLevel', () {
    test('splits levels into thirds, last bucket absorbing the remainder', () {
      expect(gridBucketForLevel(0, 10), 0);
      expect(gridBucketForLevel(2, 10), 0);
      expect(gridBucketForLevel(3, 10), 1);
      expect(gridBucketForLevel(5, 10), 1);
      expect(gridBucketForLevel(6, 10), 2);
      expect(gridBucketForLevel(9, 10), 2);
    });

    test('gridLevels below 3 still returns a valid bucket', () {
      expect(gridBucketForLevel(0, 2), 0);
      expect(gridBucketForLevel(1, 2), 1);
    });
  });

  group('gridBucketPriceRange', () {
    test('computes min/max price per bucket for a 9-level grid', () {
      final b0 = gridBucketPriceRange(bucket: 0, gridLevels: 9, lo: 1.00, step: 0.01);
      final b1 = gridBucketPriceRange(bucket: 1, gridLevels: 9, lo: 1.00, step: 0.01);
      final b2 = gridBucketPriceRange(bucket: 2, gridLevels: 9, lo: 1.00, step: 0.01);
      expect(b0.minPrice, closeTo(1.00, 1e-9));
      expect(b0.maxPrice, closeTo(1.02, 1e-9));
      expect(b1.minPrice, closeTo(1.03, 1e-9));
      expect(b1.maxPrice, closeTo(1.05, 1e-9));
      expect(b2.minPrice, closeTo(1.06, 1e-9));
      expect(b2.maxPrice, closeTo(1.08, 1e-9));
    });
  });

  group('validateGridTpLevel', () {
    test('BUY accepts a tp above the bucket max', () {
      expect(
        validateGridTpLevel(direction: OrderSide.buy, tp: 1.03, bucket: 0, gridLevels: 9, rangeStart: 1.00, rangeEnd: 1.08),
        isNull,
      );
    });

    test('BUY rejects a tp at or below the bucket max', () {
      expect(
        validateGridTpLevel(direction: OrderSide.buy, tp: 1.02, bucket: 0, gridLevels: 9, rangeStart: 1.00, rangeEnd: 1.08),
        isNotNull,
      );
    });

    test('SELL accepts a tp below the bucket min', () {
      expect(
        validateGridTpLevel(direction: OrderSide.sell, tp: 0.99, bucket: 0, gridLevels: 9, rangeStart: 1.00, rangeEnd: 1.08),
        isNull,
      );
    });

    test('SELL rejects a tp at or above the bucket min', () {
      expect(
        validateGridTpLevel(direction: OrderSide.sell, tp: 1.00, bucket: 0, gridLevels: 9, rangeStart: 1.00, rangeEnd: 1.08),
        isNotNull,
      );
    });

    test('rejects a non-positive price', () {
      expect(
        validateGridTpLevel(direction: OrderSide.buy, tp: 0, bucket: 0, gridLevels: 9, rangeStart: 1.00, rangeEnd: 1.08),
        isNotNull,
      );
    });
  });

  group('estimateGridTpProjections', () {
    test('only includes buckets with a provided TP, sized off actual planned lots', () {
      final plan = calculateGridPlan(
        balance: 10000,
        totalRiskPercent: 2.0,
        rangeStart: 1.00,
        rangeEnd: 1.02,
        gridLevels: 3,
        outerStopLoss: 0.99,
        tickValue: 1.0,
        tickSize: 0.00001,
      );
      expect(plan.levels, hasLength(3));

      final projections = estimateGridTpProjections(
        plan: plan,
        gridLevels: 3,
        direction: OrderSide.buy,
        tickValue: 1.0,
        tickSize: 0.00001,
        tp1: 1.01,
      );

      expect(projections, hasLength(1));
      final projection = projections.single;
      expect(projection.bucket, 0);
      final level0 = plan.levels.firstWhere((l) => l.index == 0);
      expect(projection.lots, closeTo(level0.lots, 1e-9));
      final expectedProfit = ((1.01 - level0.price) / 0.00001) * 1.0 * level0.lots;
      expect(projection.estimatedProfit, closeTo(expectedProfit, 1e-6));
    });

    test('returns empty when no TP is provided', () {
      final plan = calculateGridPlan(
        balance: 10000,
        totalRiskPercent: 2.0,
        rangeStart: 1.00,
        rangeEnd: 1.02,
        gridLevels: 3,
        outerStopLoss: 0.99,
        tickValue: 1.0,
        tickSize: 0.00001,
      );
      expect(
        estimateGridTpProjections(plan: plan, gridLevels: 3, direction: OrderSide.buy, tickValue: 1.0, tickSize: 0.00001),
        isEmpty,
      );
    });
  });

  group('buildScalpGridPreset', () {
    // The reason this function exists: a level on the wrong side of price
    // can't rest as a pending limit order, so the ladder is anchored at the
    // current price and runs one way only.
    test('BUY anchors at the ask and runs downward, never above it', () {
      final preset = buildScalpGridPreset(atr: 0.0012, bid: 1.09990, ask: 1.10000, direction: OrderSide.buy);

      expect(preset.rangeStart, 1.10000);
      expect(preset.rangeEnd, lessThan(1.10000));
      expect(preset.outerStopLoss, lessThan(preset.rangeEnd));
    });

    test('SELL anchors at the bid and runs upward, never below it', () {
      final preset = buildScalpGridPreset(atr: 0.0012, bid: 1.09990, ask: 1.10000, direction: OrderSide.sell);

      expect(preset.rangeStart, 1.09990);
      expect(preset.rangeEnd, greaterThan(1.09990));
      expect(preset.outerStopLoss, greaterThan(preset.rangeEnd));
    });

    test('produces an outer SL that clears the entire range, for both sides', () {
      for (final side in OrderSide.values) {
        final preset = buildScalpGridPreset(atr: 0.0012, bid: 1.09990, ask: 1.10000, direction: side);
        expect(
          validateGridOuterStopLoss(
            direction: side,
            outerStopLoss: preset.outerStopLoss,
            rangeStart: preset.rangeStart,
            rangeEnd: preset.rangeEnd,
          ),
          isNull,
          reason: 'a shared outer SL has to be valid for every level of a $side ladder',
        );
      }
    });

    test('spaces levels at atr * stepAtrMultiplier', () {
      final preset = buildScalpGridPreset(
        atr: 0.0010,
        bid: 1.09990,
        ask: 1.10000,
        direction: OrderSide.buy,
        gridLevels: 5,
        stepAtrMultiplier: 0.5,
      );

      expect(preset.step, closeTo(0.0005, 1e-12));
      // 5 levels => 4 gaps.
      expect((preset.rangeStart - preset.rangeEnd), closeTo(0.0005 * 4, 1e-12));
    });

    test('puts the stop slAtrMultiplier * atr beyond the far edge', () {
      final preset = buildScalpGridPreset(
        atr: 0.0010,
        bid: 1.09990,
        ask: 1.10000,
        direction: OrderSide.buy,
        slAtrMultiplier: 2.0,
      );

      expect(preset.rangeEnd - preset.outerStopLoss, closeTo(0.0020, 1e-12));
    });

    test('clamps gridLevels to the schema bounds rather than passing them through', () {
      expect(buildScalpGridPreset(atr: 0.001, bid: 1.0999, ask: 1.1, direction: OrderSide.buy, gridLevels: 1).gridLevels, 2);
      expect(buildScalpGridPreset(atr: 0.001, bid: 1.0999, ask: 1.1, direction: OrderSide.buy, gridLevels: 99).gridLevels, 20);
    });

    test('the resulting ladder actually sizes into placeable levels', () {
      final preset = buildScalpGridPreset(atr: 0.0012, bid: 1.09990, ask: 1.10000, direction: OrderSide.buy);
      final plan = calculateGridPlan(
        balance: 10000,
        totalRiskPercent: 2.0,
        rangeStart: preset.rangeStart,
        rangeEnd: preset.rangeEnd,
        gridLevels: preset.gridLevels,
        outerStopLoss: preset.outerStopLoss,
        tickValue: 1.0,
        tickSize: 0.00001,
      );

      expect(plan.levels, isNotEmpty);
      expect(plan.skippedLevels, 0);
    });

    test('rejects a non-positive ATR instead of producing a zero-width ladder', () {
      expect(
        () => buildScalpGridPreset(atr: 0, bid: 1.0999, ask: 1.1, direction: OrderSide.buy),
        throwsArgumentError,
      );
    });
  });

  group('estimateGridCycleTargetMoney', () {
    test('converts a percent of balance into money', () {
      expect(estimateGridCycleTargetMoney(balance: 10000, gridTpPercent: 0.25), closeTo(25.0, 1e-9));
    });

    test('returns 0 for an unknown balance or a disabled target', () {
      expect(estimateGridCycleTargetMoney(balance: 0, gridTpPercent: 0.25), 0);
      expect(estimateGridCycleTargetMoney(balance: 10000, gridTpPercent: 0), 0);
    });
  });
}

void _gridRangeSideTests() {
  group('validateGridRangeSide', () {
    String? check(OrderSide d, double a, double b) =>
        validateGridRangeSide(direction: d, rangeStart: a, rangeEnd: b, bid: 1.0850, ask: 1.0851);
    test('BUY at or below ask is fine', () {
      expect(check(OrderSide.buy, 1.0851, 1.0800), isNull);
      expect(check(OrderSide.buy, 1.0800, 1.0700), isNull);
    });
    test('BUY above ask is refused', () {
      expect(check(OrderSide.buy, 1.0900, 1.0860), isNotNull);
      expect(check(OrderSide.buy, 1.08511, 1.0800), isNotNull);
    });
    test('SELL at or above bid is fine', () {
      expect(check(OrderSide.sell, 1.0850, 1.0900), isNull);
    });
    test('SELL below bid is refused', () {
      expect(check(OrderSide.sell, 1.0800, 1.0900), isNotNull);
    });
  });
}
