import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/grid_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
