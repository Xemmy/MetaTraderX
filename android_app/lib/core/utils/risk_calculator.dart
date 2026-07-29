/// Result of a lot-size calculation. `lotSize` is clamped to
/// [minLot, maxLot]; the `isBelowBrokerMinimum` / `isAboveBrokerMaximum`
/// flags tell the caller when that clamp changed the actual risk taken, so
/// the UI can surface it instead of silently over/under-risking.
class RiskCalculationResult {
  const RiskCalculationResult({
    required this.riskAmount,
    required this.rawLotSize,
    required this.lotSize,
    required this.isBelowBrokerMinimum,
    required this.isAboveBrokerMaximum,
  });

  final double riskAmount;
  final double rawLotSize;
  final double lotSize;
  final bool isBelowBrokerMinimum;
  final bool isAboveBrokerMaximum;
}

/// Computes a position's lot size from account risk inputs:
///
///   riskAmount = accountValue * (riskPercent / 100)
///   lotSize    = riskAmount / (stopLossPoints * tickValue)
///
/// `stopLossPoints` is the SL distance in the symbol's minimum price
/// increments (points/ticks, not pips) and `tickValue` is the monetary
/// value of one point move for a 1.0 lot position in account currency —
/// both are provided by the EA's account/symbol profiling.
class RiskCalculator {
  const RiskCalculator._();

  static RiskCalculationResult calculateLotSize({
    required double accountValue,
    required double riskPercent,
    required double stopLossPoints,
    required double tickValue,
    double lotStep = 0.01,
    double minLot = 0.01,
    double maxLot = 100.0,
  }) {
    if (accountValue <= 0) {
      throw ArgumentError.value(accountValue, 'accountValue', 'must be positive');
    }
    if (riskPercent <= 0) {
      throw ArgumentError.value(riskPercent, 'riskPercent', 'must be positive');
    }
    if (stopLossPoints <= 0) {
      throw ArgumentError.value(stopLossPoints, 'stopLossPoints', 'must be positive');
    }
    if (tickValue <= 0) {
      throw ArgumentError.value(tickValue, 'tickValue', 'must be positive');
    }
    if (lotStep <= 0) {
      throw ArgumentError.value(lotStep, 'lotStep', 'must be positive');
    }
    if (minLot > maxLot) {
      throw ArgumentError('minLot ($minLot) must not exceed maxLot ($maxLot)');
    }

    final riskAmount = accountValue * (riskPercent / 100);
    final rawLotSize = riskAmount / (stopLossPoints * tickValue);
    final stepped = floorToStep(rawLotSize, lotStep);

    final belowMinimum = stepped < minLot;
    final aboveMaximum = stepped > maxLot;
    final lotSize = belowMinimum ? minLot : (aboveMaximum ? maxLot : stepped);

    return RiskCalculationResult(
      riskAmount: riskAmount,
      rawLotSize: rawLotSize,
      lotSize: lotSize,
      isBelowBrokerMinimum: belowMinimum,
      isAboveBrokerMaximum: aboveMaximum,
    );
  }

  /// Reward-to-risk ratio (e.g. `2.0` means "2:1") for a single Entry/SL/TP
  /// order, as plain price distance -- valid regardless of position size
  /// since both legs scale by the same lot size. Returns null when there's
  /// no TP set yet (nothing to compare against) or the SL distance is zero,
  /// rather than throwing: the chart order builder calls this on every
  /// partially-dragged draft, including states where TP hasn't been placed.
  static double? calculateRiskRewardRatio({required double entry, required double stopLoss, double? takeProfit}) {
    if (takeProfit == null) return null;
    final riskDistance = (entry - stopLoss).abs();
    if (riskDistance <= 0) return null;
    final rewardDistance = (takeProfit - entry).abs();
    return rewardDistance / riskDistance;
  }

  /// Rounds `value` down to the nearest multiple of `step`, guarding
  /// against binary floating-point drift. Without the epsilon nudge,
  /// `0.3 / 0.01` evaluates to `29.999999999999996` in IEEE754 doubles and
  /// floors to 29 instead of the intended 30.
  static double floorToStep(double value, double step) {
    if (value <= 0) return 0;
    const epsilon = 1e-9;
    final steps = (value / step + epsilon).floor();
    return double.parse((steps * step).toStringAsFixed(8));
  }
}
