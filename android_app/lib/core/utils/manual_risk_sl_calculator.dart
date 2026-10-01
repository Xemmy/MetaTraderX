import 'dart:math' as math;

import '../models/execute_order.dart';

/// One hand-opened position in a Manual Risk Guard group.
class ManualRiskLeg {
  const ManualRiskLeg({required this.volume, required this.openPrice});

  final double volume;
  final double openPrice;
}

/// What the Manual Risk Guard would place for one symbol + side group.
class ManualRiskSlResult {
  const ManualRiskSlResult({
    required this.totalVolume,
    required this.avgEntry,
    required this.budgetMoney,
    required this.distance,
    required this.stopLoss,
  });

  final double totalVolume;

  /// Volume-weighted average open price.
  final double avgEntry;

  /// `balance * riskPercent / 100` -- what the group may lose at [stopLoss].
  final double budgetMoney;

  /// Price distance from [avgEntry] to [stopLoss] before tick rounding.
  final double distance;

  /// The shared stop, rounded to the tick on the TIGHTER side so the loss at
  /// it never exceeds [budgetMoney].
  final double stopLoss;
}

/// The Manual Risk Guard's stop formula, mirrored from
/// mt5_ea/ManualRiskGuard.mqh so the app can preview it and so the math has
/// unit tests (the MQL5 side has no test harness). Keep the two in step.
///
///   V = total lots, avg = volume-weighted open price
///   R = balance * pct / 100
///   k = tickValue / tickSize   (money per 1.0 price move per lot)
///   BUY  S = avg - R / (k * V)      SELL  S = avg + R / (k * V)
///
/// Because avg is volume-weighted, every leg stopping at S loses exactly R in
/// total. Commission and swap are not included -- the EA ignores them too.
class ManualRiskSlCalculator {
  const ManualRiskSlCalculator._();

  /// Null when there is nothing meaningful to compute: no legs, zero volume,
  /// a non-positive balance/percent/tick figure, or a BUY whose budget is
  /// larger than the position could lose even at a zero price.
  static ManualRiskSlResult? compute({
    required List<ManualRiskLeg> legs,
    required OrderSide side,
    required double balance,
    required double riskPercent,
    required double tickValue,
    required double tickSize,
  }) {
    if (legs.isEmpty || balance <= 0 || riskPercent <= 0 || tickValue <= 0 || tickSize <= 0) return null;
    var volume = 0.0;
    var weighted = 0.0;
    for (final leg in legs) {
      volume += leg.volume;
      weighted += leg.volume * leg.openPrice;
    }
    if (volume <= 0) return null;

    final avg = weighted / volume;
    final budget = balance * riskPercent / 100;
    final k = tickValue / tickSize;
    final distance = budget / (k * volume);
    final raw = side == OrderSide.buy ? avg - distance : avg + distance;
    final stop = roundToTick(raw, tickSize, towardsHigher: side == OrderSide.buy);
    if (side == OrderSide.buy && stop <= 0) return null;

    return ManualRiskSlResult(
      totalVolume: volume,
      avgEntry: avg,
      budgetMoney: budget,
      distance: distance,
      stopLoss: stop,
    );
  }

  /// The broker's closest allowed stop for a position on [side], given the
  /// live quote and the symbol's stops/freeze level in points -- one point
  /// beyond the level, as the EA does. Returns the stop the EA would really
  /// place and whether the group is over budget (the budget stop was closer
  /// than the broker allows, so the real stop risks more than the budget).
  static ({double stopLoss, bool overBudget}) applyBrokerLimit({
    required double stopLoss,
    required OrderSide side,
    required double bid,
    required double ask,
    required double point,
    required double tickSize,
    int stopsLevelPoints = 0,
  }) {
    final gap = (stopsLevelPoints + 1) * point;
    if (side == OrderSide.buy) {
      final limit = bid - gap;
      if (stopLoss > limit) return (stopLoss: roundToTick(limit, tickSize, towardsHigher: false), overBudget: true);
    } else {
      final limit = ask + gap;
      if (stopLoss < limit) return (stopLoss: roundToTick(limit, tickSize, towardsHigher: true), overBudget: true);
    }
    return (stopLoss: stopLoss, overBudget: false);
  }

  /// Rounds [price] to a multiple of [tickSize], up or down, with an epsilon
  /// so a price already on the tick (2352.94 / 0.01) is not pushed a tick away
  /// by binary floating-point drift.
  static double roundToTick(double price, double tickSize, {required bool towardsHigher}) {
    const epsilon = 1e-9;
    final steps = towardsHigher ? (price / tickSize - epsilon).ceil() : (price / tickSize + epsilon).floor();
    final decimals = math.max(0, -(math.log(tickSize) / math.ln10).floor());
    return double.parse((steps * tickSize).toStringAsFixed(decimals + 2));
  }
}
