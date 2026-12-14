import 'format_money.dart';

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

  /// Number of ticks in a stop-loss price distance -- the `stopLossPoints`
  /// argument [calculateLotSize] expects. Mirrors the EA's
  /// `MoneyPerLotAtDistance` (BridgeEA.mq5): `tickValue` is the money per
  /// `tickSize` move, so the distance must be divided by `tickSize`, never by
  /// the pip size (which is 10x the tick on 3/5-digit symbols). Falls back to
  /// [point] when the EA reports no tick size.
  static double ticksForPriceDistance({required double distance, required double tickSize, double point = 0}) {
    final step = tickSize > 0 ? tickSize : point;
    if (step <= 0) throw ArgumentError.value(tickSize, 'tickSize', 'must be positive');
    return distance.abs() / step;
  }

  /// Loss in account currency if a [lots] position is stopped out
  /// [distance] away: `(distance / tickSize) * tickValue * lots`, the same
  /// formula the EA uses to size and budget orders.
  static double moneyAtStop({
    required double lots,
    required double distance,
    required double tickSize,
    required double tickValue,
    double point = 0,
  }) {
    return ticksForPriceDistance(distance: distance, tickSize: tickSize, point: point) * tickValue * lots;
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

/// The outcome of capping a proposed position against the account's
/// remaining drawdown budget. [lots] is what should actually be sent.
class DrawdownCapResult {
  const DrawdownCapResult({
    required this.lots,
    required this.riskUsd,
    required this.budgetUsd,
    required this.wasTrimmed,
  });

  final double lots;
  final double riskUsd;

  /// What is left of the drawdown allowance, in account currency.
  final double budgetUsd;

  /// True when [lots] is smaller than what was asked for.
  final bool wasTrimmed;
}

/// Shrinks a proposed position so its worst-case loss fits inside what is
/// left of the account's drawdown allowance.
///
/// The kill-switch already force-closes everything once drawdown is
/// breached, but that is a reaction *after* the damage. This is the
/// preventive half: a trade sized to lose more than the remaining budget is
/// scaled down to exactly fit rather than being sent and then tripping the
/// switch it was always going to trip.
///
/// Returns the request unchanged (with `wasTrimmed: false`) when the budget
/// isn't known -- no regime snapshot yet, or a stale one for another symbol.
/// Failing open matches every other guard in this app: an unknown budget is
/// not evidence of an exhausted one.
///
/// Trimmed lots are floored to [lotStep], never rounded up -- rounding up
/// would re-breach the budget the cap exists to respect. A position that
/// floors below [minLot] comes back as 0: there is no size that fits, and
/// the caller must block rather than send the minimum anyway.
DrawdownCapResult capLotsToRemainingDrawdown({
  required double requestedLots,
  required double riskUsdForRequestedLots,
  required double accountValue,
  required double? remainingDrawdownPercent,
  double lotStep = 0.01,
  double minLot = 0.01,
}) {
  final unchanged = DrawdownCapResult(
    lots: requestedLots,
    riskUsd: riskUsdForRequestedLots,
    budgetUsd: double.infinity,
    wasTrimmed: false,
  );
  if (remainingDrawdownPercent == null || accountValue <= 0) return unchanged;
  if (requestedLots <= 0 || riskUsdForRequestedLots <= 0) return unchanged;

  final budgetUsd = accountValue * (remainingDrawdownPercent.clamp(0, 100) / 100);
  if (riskUsdForRequestedLots <= budgetUsd) {
    return DrawdownCapResult(
      lots: requestedLots,
      riskUsd: riskUsdForRequestedLots,
      budgetUsd: budgetUsd,
      wasTrimmed: false,
    );
  }

  final step = lotStep > 0 ? lotStep : 0.01;
  final scaled = requestedLots * (budgetUsd / riskUsdForRequestedLots);
  final floored = (scaled / step).floor() * step;
  final capped = floored < minLot ? 0.0 : double.parse(floored.toStringAsFixed(8));
  return DrawdownCapResult(
    lots: capped,
    riskUsd: capped * (riskUsdForRequestedLots / requestedLots),
    budgetUsd: budgetUsd,
    wasTrimmed: true,
  );
}

/// Human-readable explanation of a trimmed [DrawdownCapResult], split into a
/// short headline and a full-sentence detail so the UI can wrap it in a
/// banner instead of squeezing one long string into a single label.
/// Returns null when nothing was trimmed.
({String headline, String detail, bool blocked})? describeDrawdownCap({
  required DrawdownCapResult capped,
  required double requestedLots,
  String? currency,
}) {
  if (!capped.wasTrimmed) return null;
  final budget = formatMoney(capped.budgetUsd, currency);
  if (capped.lots <= 0) {
    return (
      headline: 'Trade blocked by drawdown limit',
      detail: 'Even the smallest lot would risk more than the $budget of drawdown you have left. '
          'Tighten the stop loss or lower the risk.',
      blocked: true,
    );
  }
  return (
    headline: 'Size reduced to fit your drawdown limit',
    detail: '${requestedLots.toStringAsFixed(2)} -> ${capped.lots.toStringAsFixed(2)} lots. '
        'A stop-out now loses at most $budget, the drawdown you have left.',
    blocked: false,
  );
}
