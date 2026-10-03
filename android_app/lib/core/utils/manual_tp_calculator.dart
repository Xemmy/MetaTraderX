import '../models/ea_config.dart';
import '../models/execute_order.dart';
import 'manual_risk_sl_calculator.dart';

/// What the Manual TP Guard would place for one symbol + side group.
class ManualTpResult {
  const ManualTpResult({
    required this.totalVolume,
    required this.avgEntry,
    required this.distance,
    required this.takeProfit,
    required this.targetMoney,
  });

  final double totalVolume;

  /// Volume-weighted average open price.
  final double avgEntry;

  /// Price distance from [avgEntry] to [takeProfit] before tick rounding.
  final double distance;

  /// The shared TP, rounded to the tick on the FAR side so the profit at it
  /// is never below the target.
  final double takeProfit;

  /// Group profit if every leg closes at [takeProfit] (commission and swap
  /// excluded).
  final double targetMoney;
}

/// The Manual TP Guard's formula, mirrored from mt5_ea/ManualTpGuard.mqh so
/// the app can preview it and the math has unit tests (the MQL5 side has no
/// test harness). Keep the two in step.
///
///   V = total lots, avg = volume-weighted open price
///   k = tickValue / tickSize   (money per 1.0 price move per lot)
///   PIPS   BUY T = avg + X * pip        SELL T = avg - X * pip
///   MONEY  BUY T = avg + M / (k * V)    SELL T = avg - M / (k * V)
///
/// The EA uses the profit-side tick value; the app only has the plain one,
/// which is identical on most symbols and close on cross pairs -- fine for a
/// preview, and the EA reports the TP it really placed once the guard is on.
class ManualTpCalculator {
  const ManualTpCalculator._();

  /// Null when there is nothing meaningful to compute: no legs, zero volume,
  /// a non-positive value/tick figure, or a SELL whose target would sit at or
  /// below a zero price.
  static ManualTpResult? compute({
    required List<ManualRiskLeg> legs,
    required OrderSide side,
    required ManualTpMode mode,
    required double value,
    required double tickValue,
    required double tickSize,
    required double pipSize,
  }) {
    if (legs.isEmpty || value <= 0 || tickValue <= 0 || tickSize <= 0) return null;
    if (mode == ManualTpMode.pips && pipSize <= 0) return null;
    var volume = 0.0;
    var weighted = 0.0;
    for (final leg in legs) {
      volume += leg.volume;
      weighted += leg.volume * leg.openPrice;
    }
    if (volume <= 0) return null;

    final avg = weighted / volume;
    final k = tickValue / tickSize;
    final distance = mode == ManualTpMode.money ? value / (k * volume) : value * pipSize;
    final raw = side == OrderSide.buy ? avg + distance : avg - distance;
    final tp = ManualRiskSlCalculator.roundToTick(raw, tickSize, towardsHigher: side == OrderSide.buy);
    if (side == OrderSide.sell && tp <= 0) return null;

    return ManualTpResult(
      totalVolume: volume,
      avgEntry: avg,
      distance: distance,
      takeProfit: tp,
      targetMoney: k * volume * (tp - avg).abs(),
    );
  }

  /// Whether the EA would refuse to write [takeProfit] right now: price is
  /// already past it, or inside the broker's stops level of it (one point
  /// beyond, as the EA checks). The EA reports such a group BEYOND_PRICE.
  static bool isBeyondPrice({
    required double takeProfit,
    required OrderSide side,
    required double bid,
    required double ask,
    required double point,
    int stopsLevelPoints = 0,
  }) {
    final gap = (stopsLevelPoints + 1) * point;
    return side == OrderSide.buy ? takeProfit < bid + gap : takeProfit > ask - gap;
  }
}
