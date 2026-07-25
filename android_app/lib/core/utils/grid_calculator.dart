import 'dart:math' as math;

import '../models/execute_order.dart';
import 'risk_calculator.dart';

/// One leg of a Strategy X grid plan.
class GridLevelPlan {
  const GridLevelPlan({required this.index, required this.price, required this.lots});

  /// Original 0-based level index within the full requested grid, i.e.
  /// before levels that landed below the broker's minimum lot were dropped
  /// -- needed to recompute this leg's TP1/TP2/TP3 bucket the same way the
  /// EA does (see [gridBucketForLevel]), since a dropped level would
  /// otherwise shift a plain list-position-based bucket assignment.
  final int index;
  final double price;
  final double lots;
}

/// Preview of what a DEPLOY_STRATEGY_X deploy will actually place, computed
/// with the exact same formula as the EA (StrategyXGrid.mqh's
/// HandleDeployStrategyX): equal dollar risk per level, not equal lots --
/// each level's distance to the single shared [outerStopLoss] differs, so
/// an even lot split would give each level a different actual risk.
class GridPlan {
  const GridPlan({
    required this.levels,
    required this.totalLots,
    required this.totalRiskMoney,
    required this.riskPerLevelMoney,
    required this.skippedLevels,
  });

  /// Only levels whose computed lot size met the broker minimum -- a level
  /// that would round below it is left out entirely (matching the EA, which
  /// skips rather than rounds up and over-risks).
  final List<GridLevelPlan> levels;

  final double totalLots;
  final double totalRiskMoney;
  final double riskPerLevelMoney;

  /// Count of requested levels that were dropped for landing below the
  /// broker's minimum lot size.
  final int skippedLevels;
}

/// Validates that a shared outer stop loss is on the correct side of the
/// *entire* range for [direction] -- every grid level shares this one stop,
/// and a stop can only ever be valid on one side of an entry (below for a
/// BUY, above for a SELL), so it must clear every level, not just the
/// nearest one. Mirrors StrategyXGrid.mqh's HandleDeployStrategyX check.
String? validateGridOuterStopLoss({
  required OrderSide direction,
  required double outerStopLoss,
  required double rangeStart,
  required double rangeEnd,
}) {
  if (outerStopLoss <= 0) return 'Outer stop loss must be a positive price';
  final lo = math.min(rangeStart, rangeEnd);
  final hi = math.max(rangeStart, rangeEnd);
  if (direction == OrderSide.buy && outerStopLoss >= lo) {
    return 'Outer stop loss must be below the entire range for a BUY grid';
  }
  if (direction == OrderSide.sell && outerStopLoss <= hi) {
    return 'Outer stop loss must be above the entire range for a SELL grid';
  }
  return null;
}

GridPlan calculateGridPlan({
  required double balance,
  required double totalRiskPercent,
  required double rangeStart,
  required double rangeEnd,
  required int gridLevels,
  required double outerStopLoss,
  required double tickValue,
  required double tickSize,
  double lotStep = 0.01,
  double minLot = 0.01,
  double maxLot = 100.0,
}) {
  if (balance <= 0) throw ArgumentError.value(balance, 'balance', 'must be positive');
  if (totalRiskPercent <= 0) throw ArgumentError.value(totalRiskPercent, 'totalRiskPercent', 'must be positive');
  if (gridLevels < 2) throw ArgumentError.value(gridLevels, 'gridLevels', 'must be at least 2');
  if (tickValue <= 0 || tickSize <= 0) throw ArgumentError('tickValue and tickSize must be positive');
  if (rangeStart == rangeEnd) throw ArgumentError('rangeStart and rangeEnd must differ');

  final lo = math.min(rangeStart, rangeEnd);
  final hi = math.max(rangeStart, rangeEnd);
  final step = (hi - lo) / (gridLevels - 1);
  final totalRiskMoney = balance * (totalRiskPercent / 100);
  final riskPerLevelMoney = totalRiskMoney / gridLevels;

  final levels = <GridLevelPlan>[];
  var skipped = 0;

  for (var i = 0; i < gridLevels; i++) {
    final levelPrice = lo + step * i;
    final slDistance = (levelPrice - outerStopLoss).abs();
    if (slDistance <= 0) {
      skipped++;
      continue;
    }

    final moneyPerLot = (slDistance / tickSize) * tickValue;
    final rawLots = moneyPerLot > 0 ? riskPerLevelMoney / moneyPerLot : 0.0;
    final steppedLots = RiskCalculator.floorToStep(math.min(rawLots, maxLot), lotStep);
    if (steppedLots < minLot) {
      skipped++;
      continue;
    }

    levels.add(GridLevelPlan(index: i, price: levelPrice, lots: steppedLots));
  }

  final totalLots = levels.fold<double>(0, (sum, level) => sum + level.lots);

  return GridPlan(
    levels: levels,
    totalLots: totalLots,
    totalRiskMoney: totalRiskMoney,
    riskPerLevelMoney: riskPerLevelMoney,
    skippedLevels: skipped,
  );
}

/// Splits `[0, gridLevels)` into thirds by index, last bucket absorbing any
/// remainder -- mirrors mt5_ea/StrategyXGrid.mqh's GridBucketForLevel
/// exactly, so the app's TP1/TP2/TP3 preview always agrees with which
/// bucket the EA actually assigns a given level to.
int gridBucketForLevel(int level, int gridLevels) {
  final bucketSize = math.max(1, gridLevels ~/ 3);
  return math.min(level ~/ bucketSize, 2);
}

/// The `[minPrice, maxPrice]` span of level prices in `bucket` (0/1/2),
/// given the grid's `lo`/`step`. Mirrors StrategyXGrid.mqh's
/// GridBucketPriceRange -- prices increase monotonically with index
/// regardless of direction, so a bucket's max price is always at its
/// highest index and its min at its lowest.
({double minPrice, double maxPrice}) gridBucketPriceRange({
  required int bucket,
  required int gridLevels,
  required double lo,
  required double step,
}) {
  final bucketSize = math.max(1, gridLevels ~/ 3);
  final startIdx = bucket * bucketSize;
  final endIdx = bucket == 2 ? gridLevels - 1 : math.min(bucketSize * (bucket + 1) - 1, gridLevels - 1);
  return (minPrice: lo + step * startIdx, maxPrice: lo + step * endIdx);
}

/// Validates one TP1/TP2/TP3 bucket price the same way the EA does: since
/// every leg in a bucket shares that one price, it must clear *every*
/// entry in the bucket in the profit direction (above the bucket's highest
/// entry for a BUY grid, below its lowest for a SELL grid) -- same
/// reasoning as [validateGridOuterStopLoss].
String? validateGridTpLevel({
  required OrderSide direction,
  required double tp,
  required int bucket,
  required int gridLevels,
  required double rangeStart,
  required double rangeEnd,
}) {
  if (tp <= 0) return 'Must be a positive price';
  final lo = math.min(rangeStart, rangeEnd);
  final hi = math.max(rangeStart, rangeEnd);
  final step = (hi - lo) / (gridLevels - 1);
  final range = gridBucketPriceRange(bucket: bucket, gridLevels: gridLevels, lo: lo, step: step);
  if (direction == OrderSide.buy && tp <= range.maxPrice) {
    return 'Must be above every entry in this bucket for a BUY grid';
  }
  if (direction == OrderSide.sell && tp >= range.minPrice) {
    return 'Must be below every entry in this bucket for a SELL grid';
  }
  return null;
}

/// Approximate total $ profit for one TP1/TP2/TP3 bucket if every planned
/// level in [plan] that falls in that bucket fills and hits [price] --
/// summed leg-by-leg since each leg's own entry price (and so its distance
/// to a shared bucket TP) differs slightly. "Approximate" for the same
/// reason as the rest of this file's previews: it assumes every planned
/// level actually fills and ignores commission/swap.
class GridTpProjection {
  const GridTpProjection({required this.bucket, required this.price, required this.lots, required this.estimatedProfit});

  /// 0/1/2 for TP1/TP2/TP3.
  final int bucket;
  final double price;
  final double lots;
  final double estimatedProfit;
}

List<GridTpProjection> estimateGridTpProjections({
  required GridPlan plan,
  required int gridLevels,
  required OrderSide direction,
  required double tickValue,
  required double tickSize,
  double? tp1,
  double? tp2,
  double? tp3,
}) {
  final tps = [tp1, tp2, tp3];
  final results = <GridTpProjection>[];
  for (var bucket = 0; bucket < 3; bucket++) {
    final tp = tps[bucket];
    if (tp == null) continue;

    var lots = 0.0;
    var profit = 0.0;
    for (final level in plan.levels) {
      if (gridBucketForLevel(level.index, gridLevels) != bucket) continue;
      final distance = direction == OrderSide.buy ? tp - level.price : level.price - tp;
      if (distance <= 0) continue; // shouldn't happen for a validated tp, but stay defensive
      lots += level.lots;
      profit += (distance / tickSize) * tickValue * level.lots;
    }
    if (lots > 0) {
      results.add(GridTpProjection(bucket: bucket, price: tp, lots: lots, estimatedProfit: profit));
    }
  }
  return results;
}
