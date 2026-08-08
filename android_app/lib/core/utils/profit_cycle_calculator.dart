/// Pure mirror of the shave arithmetic and clamp bounds in
/// mt5_ea/ProfitCycle.mqh.
///
/// MQL5 has no unit-test harness in this repo, so the arithmetic that
/// decides how much of a losing position a scalp's profit buys back is
/// ported here and tested here, with the MQL5 kept as its mirror. Same
/// arrangement as rescue_calculator.dart <-> RescueHedge.mqh. When one side
/// changes, both must -- the tests in test/profit_cycle_calculator_test.dart
/// are what catch the drift.
library;

import 'rescue_calculator.dart' show normalizeVolume;

/// Hard bounds, mirroring the `kPc*` consts. They are `const` in the EA and
/// deliberately not inputs, for the reason every bound there is: a limit the
/// wire can widen is not a limit.
const double kPcMinReinvestRatio = 0.10;
const double kPcMaxReinvestRatio = 0.95;
const double kPcMinAtrGridMult = 0.5;
const double kPcMaxAtrGridMult = 10.0;
const double kPcMinScalpVolume = 0.01;
const double kPcMaxScalpVolume = 5.0;
const double kPcMinScalpLossMoney = 0.0;
const double kPcMaxScalpLossMoney = 1000000.0;
const int kPcMinTpAtrMult = 1;
const int kPcMaxTpAtrMult = 10;

/// The result of applying one scalp's realized profit to a losing position.
class ShaveOutcome {
  const ShaveOutcome({
    required this.cashForShave,
    required this.reservedToEquity,
    required this.shaveVolume,
    required this.lossRealized,
    required this.creditBufferAfter,
    required this.buffered,
    required this.isFinalClose,
  });

  /// Post-ratio cash this shave had available: the incoming buffer plus the
  /// reinvested share of the new profit.
  final double cashForShave;

  /// The withheld share of the NEW profit only. A real equity gain.
  final double reservedToEquity;

  /// Lots to close off the target. 0 when nothing is closed this round.
  final double shaveVolume;

  /// Floating loss this close converts into realized loss. Always <=
  /// [cashForShave], because the volume only ever rounds down.
  final double lossRealized;

  /// Cash carried forward, including the rounding remainder.
  final double creditBufferAfter;

  /// True when the cash did not buy a whole lot step and was banked instead.
  final bool buffered;

  /// True when this closes the whole remaining position rather than a slice.
  final bool isFinalClose;
}

/// How much of a losing position one scalp's realized profit buys back.
///
/// The arithmetic, stated once because it is non-obvious:
///
///     V_shave = V_losing * (cashForShave / floatingLoss)
///
/// Closing `V_shave` **realizes** that fraction of the floating loss. With
/// 1.00 lot floating -100 and a +10 scalp at 80%: 0.08 lots close, realizing
/// -8. The account is +2 and the position is 8% smaller. The slice of loss is
/// paid for by the scalp rather than out of equity.
///
/// [floatingLoss] is a POSITIVE cash figure and **must** include swap and
/// commission, or every shave under-closes. Pass 0 (or less) when the
/// position is not actually losing: there is nothing to amortize, and the
/// cash is buffered rather than used to close a winner nobody asked to close.
ShaveOutcome computeShave({
  required double realizedScalpProfit,
  required double creditBuffer,
  required double reinvestmentRatio,
  required double targetVolume,
  required double floatingLoss,
  required double volumeMin,
  required double volumeStep,
}) {
  final ratio = reinvestmentRatio.clamp(kPcMinReinvestRatio, kPcMaxReinvestRatio).toDouble();

  // The reserve is withheld ONCE, here, as the cash arrives. That is what
  // makes [creditBuffer] post-ratio money throughout -- buffering pre-ratio
  // cash and multiplying again next round would take the reserve twice off
  // the same money, decaying the buffer a little on every single scalp.
  final reserved = realizedScalpProfit * (1 - ratio);
  final cashForShave = creditBuffer + realizedScalpProfit * ratio;

  ShaveOutcome bufferAll({bool finalClose = false}) => ShaveOutcome(
        cashForShave: cashForShave,
        reservedToEquity: reserved,
        shaveVolume: 0,
        lossRealized: 0,
        creditBufferAfter: cashForShave,
        buffered: true,
        isFinalClose: finalClose,
      );

  if (targetVolume <= 0 || floatingLoss <= 0) return bufferAll();

  final rawVolume = targetVolume * cashForShave / floatingLoss;

  // FINAL-CLOSE RULE. A position never reaches 0.00 lots -- it closes and
  // vanishes. Without this the last sub-minimum remainder would be
  // unshaveable forever and the cycle would run on a stub it can never
  // clear. Gated on the cash actually covering that remainder's share of the
  // loss, so it never realizes more than the scalps funded.
  if (targetVolume <= volumeMin + 1e-8 && rawVolume >= targetVolume - 1e-8) {
    return ShaveOutcome(
      cashForShave: cashForShave,
      reservedToEquity: reserved,
      shaveVolume: targetVolume,
      lossRealized: floatingLoss,
      creditBufferAfter: (cashForShave - floatingLoss).clamp(0.0, double.infinity).toDouble(),
      buffered: false,
      isFinalClose: true,
    );
  }

  final volume = normalizeVolume(rawVolume, volumeMin: volumeMin, volumeStep: volumeStep);

  // BUFFER RULE. Below the broker minimum, rounding UP would realize more
  // loss than this scalp paid for. Keep the cash and wait for the next win.
  if (volume < volumeMin || volume <= 0) return bufferAll();

  final lossRealized = floatingLoss * volume / targetVolume;

  return ShaveOutcome(
    cashForShave: cashForShave,
    reservedToEquity: reserved,
    shaveVolume: volume,
    lossRealized: lossRealized,
    // The remainder is CARRIED, not discarded. NormalizeVolume only rounds
    // down, so there is always a little left over; dropping it would leak
    // cash on every shave.
    creditBufferAfter: (cashForShave - lossRealized).clamp(0.0, double.infinity).toDouble(),
    buffered: false,
    isFinalClose: false,
  );
}

/// What a cycle has really cost or earned so far.
///
/// Scalps banked (wins AND losses, costs included) minus the loss those
/// scalps converted from floating to realized. This is the number the
/// feature must be judged by; shaved volume alone reads as progress even
/// while the account goes backwards.
double netCashEffect({required double scalpPnlCumulative, required double lossRealized}) =>
    scalpPnlCumulative - lossRealized;

/// Whether the cumulative scalp P&L has reached the abort limit.
///
/// [maxScalpLossMoney] of 0 means no automatic abort at all -- the trader is
/// the only stop, and the UI has to say which applies rather than leaving it
/// implied. Mirrors PcCheckScalpLossBudget.
bool shouldAbortCycle({required double scalpPnlCumulative, required double maxScalpLossMoney}) {
  if (maxScalpLossMoney <= 0) return false;
  return scalpPnlCumulative <= -maxScalpLossMoney;
}

/// Clamps a requested cycle config to what the EA will actually honour, so
/// the confirm dialog shows the values that will really be used rather than
/// the ones that were asked for.
class ProfitCycleConfig {
  const ProfitCycleConfig({
    required this.reinvestmentRatio,
    required this.atrGridMult,
    required this.scalpVolume,
    required this.maxScalpLossMoney,
    required this.tpAtrMult,
  });

  final double reinvestmentRatio;
  final double atrGridMult;
  final double scalpVolume;
  final double maxScalpLossMoney;
  final int tpAtrMult;

  /// Whether the EA will stop this cycle on its own, or whether the trader
  /// is the only stop.
  bool get hasAutomaticAbort => maxScalpLossMoney > 0;

  /// The share of each scalp that is kept rather than spent, as a real
  /// equity gain.
  double get equityBufferRatio => 1 - reinvestmentRatio;
}

ProfitCycleConfig clampProfitCycleConfig({
  double reinvestmentRatio = 0.80,
  double atrGridMult = 1.5,
  double scalpVolume = 0.01,
  double maxScalpLossMoney = 50,
  int tpAtrMult = 1,
}) =>
    ProfitCycleConfig(
      // Never 1.0: a cycle that reinvested everything would have nothing
      // behind it in a losing streak, which is exactly the situation the
      // buffer exists for.
      reinvestmentRatio: reinvestmentRatio.clamp(kPcMinReinvestRatio, kPcMaxReinvestRatio).toDouble(),
      atrGridMult: atrGridMult.clamp(kPcMinAtrGridMult, kPcMaxAtrGridMult).toDouble(),
      scalpVolume: scalpVolume.clamp(kPcMinScalpVolume, kPcMaxScalpVolume).toDouble(),
      // 0 survives the clamp deliberately -- it is how the abort is turned
      // off, not an invalid value.
      maxScalpLossMoney: maxScalpLossMoney.clamp(kPcMinScalpLossMoney, kPcMaxScalpLossMoney).toDouble(),
      tpAtrMult: tpAtrMult.clamp(kPcMinTpAtrMult, kPcMaxTpAtrMult),
    );
