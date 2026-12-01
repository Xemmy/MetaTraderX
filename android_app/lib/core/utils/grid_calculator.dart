import 'dart:math' as math;

import '../models/execute_order.dart';
import 'risk_calculator.dart';

/// One leg of a Strategy X grid plan.
class GridLevelPlan {
  const GridLevelPlan({required this.index, required this.price, required this.lots, this.riskMoney});

  /// Original 0-based level index within the full requested grid, i.e.
  /// before levels that landed below the broker's minimum lot were dropped
  /// -- needed to recompute this leg's TP1/TP2/TP3 bucket the same way the
  /// EA does (see [gridBucketForLevel]), since a dropped level would
  /// otherwise shift a plain list-position-based bucket assignment.
  final int index;
  final double price;
  final double lots;

  /// What this leg loses if it stops out at the grid's outer SL. Equal
  /// across levels under the default equal-risk split; uneven under a lot
  /// split, which is the point of showing it.
  final double? riskMoney;
}

/// Preview of what a DEPLOY_STRATEGY_X deploy will actually place, computed
/// with the exact same formula as the EA (StrategyXGrid.mqh's
/// PlaceGridLevels). By default that is equal dollar risk per level, not
/// equal lots -- each level's distance to the single shared [outerStopLoss]
/// differs, so an even lot split would give each level a different actual
/// risk. With a lot split (`lotWeights`) the lots follow the weights instead
/// and the SAME total risk is re-shaped across the levels.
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

/// A Scalp Grid ladder derived from a live ATR reading -- the numbers that
/// fill Range Start / Range End / Outer SL / Grid Levels in one tap.
class ScalpGridPreset {
  const ScalpGridPreset({
    required this.rangeStart,
    required this.rangeEnd,
    required this.outerStopLoss,
    required this.gridLevels,
    required this.step,
  });

  /// The near edge -- the level sitting at the current price, which is the one
  /// that fills at market. Always the anchor, for both directions.
  final double rangeStart;

  /// The far edge, [step] * (gridLevels - 1) away from [rangeStart] on the
  /// side the grid trades into.
  final double rangeEnd;

  final double outerStopLoss;
  final int gridLevels;

  /// Spacing between adjacent levels, i.e. `atr * stepAtrMultiplier`.
  final double step;
}

/// Builds a Scalp Grid ladder from a live ATR reading: a tight, evenly spaced
/// run of levels anchored at the current price and extending *only* in the
/// direction the grid trades -- down from the ask for a BUY, up from the bid
/// for a SELL.
///
/// Anchoring is the whole point, and it matches what the deploy form's
/// `_applyRangeAroundMid` already does (strategy_x_grid_form.dart): a level on
/// the wrong side of price cannot rest as a pending limit order. Only the
/// level within one spread of price goes at market (see StrategyXGrid.mqh's
/// SubmitGridLevel); everything else is submitted as a BUY_LIMIT/SELL_LIMIT,
/// which the broker rejects outright if it sits on the wrong side.
///
/// [stepAtrMultiplier] defaults to 0.5 rather than the 1.5 the general
/// Auto-Grid Suggestion uses -- a scalp ladder wants levels close enough
/// together that ordinary noise fills several of them.
///
/// Only the ladder's *shape* is decided here. Its position is re-derived by
/// the EA at deploy instant when `autoRecenter` is set, which is why nothing
/// in this function needs to survive the round trip except the width and the
/// outer-SL offset distance.
ScalpGridPreset buildScalpGridPreset({
  required double atr,
  required double bid,
  required double ask,
  required OrderSide direction,
  int gridLevels = 5,
  double stepAtrMultiplier = 0.5,
  double slAtrMultiplier = 2.0,
  int maxGridLevels = 20,
}) {
  if (atr <= 0) throw ArgumentError.value(atr, 'atr', 'must be positive');
  if (bid <= 0 || ask <= 0) throw ArgumentError('bid and ask must be positive');
  if (stepAtrMultiplier <= 0) {
    throw ArgumentError.value(stepAtrMultiplier, 'stepAtrMultiplier', 'must be positive');
  }
  if (slAtrMultiplier <= 0) {
    throw ArgumentError.value(slAtrMultiplier, 'slAtrMultiplier', 'must be positive');
  }

  // 2 is the schema's floor for gridLevels; maxGridLevels mirrors its ceiling
  // (the EA clamps again to its own, stricter InpMaxGridLevels).
  final levels = gridLevels.clamp(2, maxGridLevels).toInt();
  final step = atr * stepAtrMultiplier;
  final width = step * (levels - 1);
  final slOffset = atr * slAtrMultiplier;

  final isBuy = direction == OrderSide.buy;
  // A BUY ladder hangs below the ask and its shared stop sits below the whole
  // range; a SELL ladder is the mirror. Deriving the stop from the far edge
  // (not the anchor) is what guarantees it clears every level, which is what
  // validateGridOuterStopLoss checks.
  final anchor = isBuy ? ask : bid;
  final far = isBuy ? anchor - width : anchor + width;
  final outerStopLoss = isBuy ? far - slOffset : far + slOffset;

  return ScalpGridPreset(
    rangeStart: anchor,
    rangeEnd: far,
    outerStopLoss: outerStopLoss,
    gridLevels: levels,
    step: step,
  );
}

/// The `$` a Scalp Grid cycle is aiming at, for display beside the percent the
/// trader actually enters.
///
/// Advisory only: the EA re-resolves the same percent against
/// AccountInfoDouble(ACCOUNT_BALANCE) at the start of every cycle, so this
/// figure drifts from the real target as the balance moves and as the app's
/// cached balance ages. Label it as an estimate rather than implying the two
/// are the same number.
double estimateGridCycleTargetMoney({
  required double balance,
  required double gridTpPercent,
}) {
  if (balance <= 0 || gridTpPercent <= 0) return 0;
  return balance * (gridTpPercent / 100);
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
  // DEPLOY_STRATEGY_X.lotWeights, nearest-market level first, plus the side
  // needed to know which end of the range that is. Both or neither.
  List<double>? lotWeights,
  OrderSide? direction,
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

  final moneyPerLotByLevel = [
    for (var i = 0; i < gridLevels; i++) ((lo + step * i - outerStopLoss).abs() / tickSize) * tickValue,
  ];
  final weightsByLevel = lotWeights == null || direction == null
      ? null
      : lotWeightsByLevel(lotWeights, direction, gridLevels);
  final rawLotsByLevel = gridLevelRawLots(moneyPerLotByLevel, totalRiskMoney, weightsByLevel);

  final levels = <GridLevelPlan>[];
  var skipped = 0;

  for (var i = 0; i < gridLevels; i++) {
    final levelPrice = lo + step * i;
    final moneyPerLot = moneyPerLotByLevel[i];
    if (moneyPerLot <= 0) {
      skipped++;
      continue;
    }

    final steppedLots = RiskCalculator.floorToStep(math.min(rawLotsByLevel[i], maxLot), lotStep);
    if (steppedLots < minLot) {
      skipped++;
      continue;
    }

    levels.add(GridLevelPlan(index: i, price: levelPrice, lots: steppedLots, riskMoney: steppedLots * moneyPerLot));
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

/// Maps DEPLOY_STRATEGY_X.lotWeights (nearest-market level first) onto
/// ascending level index (level 0 = the range's LOW edge). A BUY grid's
/// nearest level is the top of its range, so its weights reverse; a SELL
/// grid's is the bottom. Mirrors StrategyXGrid.mqh's GridLotWeightsByLevel
/// and vps_bridge's lotWeightsByLevel. Null when the count doesn't match.
List<double>? lotWeightsByLevel(List<double> lotWeights, OrderSide direction, int gridLevels) {
  if (lotWeights.length != gridLevels) return null;
  return direction == OrderSide.buy ? lotWeights.reversed.toList() : List<double>.of(lotWeights);
}

/// Unrounded lots per level. Without weights: equal money at risk per level
/// (the EA's default). With weights: `lots_i = K * w_i`, K chosen so the
/// whole ladder stopping out still costs [totalRiskMoney]. A level with no
/// stop distance gets 0 (the EA skips it).
List<double> gridLevelRawLots(List<double> moneyPerLotByLevel, double totalRiskMoney, List<double>? weightsByLevel) {
  final n = moneyPerLotByLevel.length;
  if (weightsByLevel == null || weightsByLevel.length != n) {
    final riskPerLevel = totalRiskMoney / n;
    return [for (final m in moneyPerLotByLevel) m > 0 ? riskPerLevel / m : 0.0];
  }
  var weightedMoney = 0.0;
  for (var i = 0; i < n; i++) {
    if (moneyPerLotByLevel[i] > 0) weightedMoney += weightsByLevel[i] * moneyPerLotByLevel[i];
  }
  if (weightedMoney <= 0) return List<double>.filled(n, 0);
  final k = totalRiskMoney / weightedMoney;
  return [for (var i = 0; i < n; i++) moneyPerLotByLevel[i] > 0 ? k * weightsByLevel[i] : 0.0];
}

/// Splits `[0, gridLevels)` into [parts] buckets by index (3 = TP1/TP2/TP3
/// thirds, 4 = quarters whose last one is a runner with no TP --
/// DEPLOY_STRATEGY_X.tpParts), last bucket absorbing any remainder. Mirrors
/// mt5_ea/StrategyXGrid.mqh's GridBucketForLevel exactly, so the app's
/// preview always agrees with which bucket the EA assigns a given level to.
int gridBucketForLevel(int level, int gridLevels, [int parts = 3]) {
  final p = parts == 4 ? 4 : 3;
  final bucketSize = math.max(1, gridLevels ~/ p);
  return math.min(level ~/ bucketSize, p - 1);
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
  int parts = 3,
}) {
  final p = parts == 4 ? 4 : 3;
  final bucketSize = math.max(1, gridLevels ~/ p);
  final startIdx = math.min(bucket * bucketSize, gridLevels - 1);
  final endIdx = bucket == p - 1 ? gridLevels - 1 : math.min(bucketSize * (bucket + 1) - 1, gridLevels - 1);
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
  int parts = 3,
}) {
  if (tp <= 0) return 'Must be a positive price';
  final lo = math.min(rangeStart, rangeEnd);
  final hi = math.max(rangeStart, rangeEnd);
  final step = (hi - lo) / (gridLevels - 1);
  final range = gridBucketPriceRange(bucket: bucket, gridLevels: gridLevels, lo: lo, step: step, parts: parts);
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

/// Whether a typed grid range can rest as limit orders at the live price.
///
/// The EA places BUY_LIMIT / SELL_LIMIT legs only, so a BUY range must sit at
/// or below the [ask] and a SELL range at or above the [bid]. Returns a short
/// reason, or null when the range is fine.
String? validateGridRangeSide({
  required OrderSide direction,
  required double rangeStart,
  required double rangeEnd,
  required double bid,
  required double ask,
}) {
  final lo = math.min(rangeStart, rangeEnd);
  final hi = math.max(rangeStart, rangeEnd);
  if (direction == OrderSide.buy && hi > ask) {
    return 'A BUY grid must sit at or below the current ask ($ask).';
  }
  if (direction == OrderSide.sell && lo < bid) {
    return 'A SELL grid must sit at or above the current bid ($bid).';
  }
  return null;
}
