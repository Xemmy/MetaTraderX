import 'dart:math' as math;

import '../models/execute_order.dart';
import 'risk_calculator.dart';

/// One leg of a Strategy X grid plan.
class GridLevelPlan {
  const GridLevelPlan({required this.price, required this.lots});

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

    levels.add(GridLevelPlan(price: levelPrice, lots: steppedLots));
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
