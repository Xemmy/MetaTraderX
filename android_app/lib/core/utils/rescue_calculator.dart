/// Pure helpers mirroring the Rescue Hedge guardrail arithmetic in
/// mt5_ea/RescueHedge.mqh.
///
/// MQL5 has no unit-test harness in this repo, so the arithmetic that
/// decides whether a hedge is safe to open is ported here and tested here,
/// with the MQL5 kept as its mirror. Same arrangement as
/// grid_calculator.dart <-> StrategyXGrid.mqh. When one side changes, both
/// must -- the tests in test/rescue_calculator_test.dart are what catch the
/// drift.
library;

/// The largest hedge that may be opened right now, in lots.
///
/// This is G1, the anti-reversal invariant: live hedge + in-flight +
/// proposed must never exceed the host's REMAINING volume, so the pair is
/// at worst flat and never net-reversed.
///
/// Returns 0 when no hedge may be opened. Note especially that it returns 0
/// rather than [volumeMin] when the wanted size rounds below the broker
/// minimum -- ScaleOutAll's round-up-to-minimum fallback is deliberately
/// NOT reused here, because rounding a sub-minimum hedge up would breach
/// the ceiling whenever the minimum exceeds what remains of the host,
/// flipping the pair net-reversed. "This position is too small to hedge" is
/// the correct answer, not "hedge it with more than it holds".
double maxHedgeVolume({
  required double hostRemaining,
  required double liveHedge,
  required double inFlight,
  required double hedgeRatio,
  required double volumeMin,
  required double volumeStep,
}) {
  if (hostRemaining <= 0) return 0;
  if (hedgeRatio <= 0) return 0;

  // Mirrors the EA's cap: a ratio above 1.0 is clamped, never honoured.
  final ratio = hedgeRatio > 1.0 ? 1.0 : hedgeRatio;

  final headroom = hostRemaining - liveHedge - inFlight;
  if (headroom <= 0) return 0;

  var wanted = hostRemaining * ratio;
  if (wanted > headroom) wanted = headroom;

  final normalized = normalizeVolume(wanted, volumeMin: volumeMin, volumeStep: volumeStep);
  if (normalized < volumeMin) return 0;

  final eps = volumeStep > 0 ? volumeStep * 0.5 : 1e-7;
  if (liveHedge + inFlight + normalized > hostRemaining + eps) return 0;

  return normalized;
}

/// Rounds a volume down to the broker's step. Down, never up: rounding up
/// is how a hedge ends up larger than the thing it protects.
double normalizeVolume(double volume, {required double volumeMin, required double volumeStep}) {
  if (volume <= 0) return 0;
  final step = volumeStep > 0 ? volumeStep : 0.01;
  final steps = (volume / step).floor();
  final rounded = steps * step;
  // Guard the classic binary-float residue (0.1 + 0.2 territory) so a
  // volume that is exactly on a step doesn't fall a step short.
  final snapped = double.parse(rounded.toStringAsFixed(8));
  if (snapped < volumeMin) return snapped;
  return snapped;
}

/// How much of the live hedge must be closed because the host shrank below
/// it -- the trader partial-closed by hand, leaving the pair momentarily
/// net-reversed by an act that wasn't the EA's.
///
/// Returns 0 when the hedge is within the ceiling.
double hedgeTrimLots({
  required double hostRemaining,
  required double liveHedge,
  required double volumeStep,
}) {
  if (liveHedge <= 0) return 0;
  final eps = volumeStep > 0 ? volumeStep * 0.5 : 1e-7;
  if (liveHedge <= hostRemaining + eps) return 0;
  return liveHedge - hostRemaining;
}

/// The stop price for a hedge leg, from a price DISTANCE in the symbol's own
/// quote currency (e.g. USD for XAUUSD).
///
/// A distance rather than an absolute price is itself the safety property:
/// it cannot land on the wrong side of an entry the caller cannot see. A
/// BUY's stop sits below entry, a SELL's above.
///
/// This used to take a pip count plus a `pipSize` multiplier, mirroring the
/// EA's old FX-style PipsToPoints/PipSize conversion. That convention
/// assumes a forex quote (a 3- or 5-digit quote gets a x10 pip multiplier),
/// which on a 3-digit XAUUSD quote silently turned "150 pips" into $1.50 --
/// inside normal gold noise and rejected by the broker as INVALID_STOPS.
/// Taking the distance directly avoids the ambiguity entirely.
double hedgeStopPrice({
  required double entry,
  required double slDistance,
  required bool hedgeIsBuy,
}) {
  final distance = slDistance.abs();
  return hedgeIsBuy ? entry - distance : entry + distance;
}

/// The percentage of live price the hedge stop falls back to when ATR is
/// unavailable. Mirrors `kRescueFallbackSlPercent` in RescueHedge.mqh, which
/// is a `const` there and not an input, for the same reason it is a constant
/// here: a bound the wire can widen is not a bound.
const double kRescueFallbackSlPercent = 0.003;

/// The hedge stop distance used when ATR cannot be read (fresh symbol,
/// insufficient history). Mirrors `RescueFallbackHedgeSlDistance`.
///
/// A flat number cannot work, and this file's own [hedgeStopPrice] comment
/// records one half of why: "150 pips" meant $1.50 on gold. The other half
/// came later, when a flat $15 tuned for gold meant nothing against a
/// six-figure BTC quote and was rejected as INVALID_STOPS.
///
/// So it scales off two things needing no price history -- which is exactly
/// the situation it exists for:
///
///  - [kRescueFallbackSlPercent] of live price, tracking the instrument's own
///    scale without special-casing any symbol;
///  - [minSlSpreadMult] multiples of the live spread, which is the same floor
///    the EA's `RescueCheckHedgeSl` then tests the result against.
///
/// Taking the MAX is what guarantees the second property below: this can
/// never return a distance the EA's own sibling guard would refuse, which is
/// the failure that left a BTCUSD rescue silently never arming.
///
/// [lastResort] is returned only when price and spread are both unreadable,
/// so the chain always ends in a number rather than a zero that would trip
/// the "never without a stop loss" check downstream.
double fallbackHedgeSlDistance({
  required double bid,
  required double ask,
  double minSlSpreadMult = 5.0,
  double lastResort = 15.0,
}) {
  final spread = (ask > 0 && bid > 0) ? ask - bid : 0.0;
  final price = bid > 0 ? bid : ask;

  final byPercent = price > 0 ? price * kRescueFallbackSlPercent : 0.0;
  final bySpread = spread > 0 ? spread * minSlSpreadMult : 0.0;
  final distance = byPercent > bySpread ? byPercent : bySpread;

  if (distance <= 0) return lastResort;
  return distance;
}

/// The one number the exit and the abort both judge: everything banked so
/// far plus everything still floating on both legs.
double rescueNet({
  required double bankedProfit,
  required double hostFloating,
  required double hedgeFloating,
}) =>
    bankedProfit + hostFloating + hedgeFloating;

/// Whether the rescue has reached its target and should close both sides.
bool shouldClose({required double net, required double netTarget}) => net >= netTarget;

/// Whether the optional combined-loss abort has tripped.
///
/// [abortLossMoney] of 0 means no automatic abort at all -- the trader is
/// the only stop. The EA's shipped default is 50, not 0: a whipsaw market
/// can otherwise spend the entire cycle-budget ceiling as realized hedge
/// losses before that cap ever engages. This returns false only when
/// [abortLossMoney] is 0, and the UI is responsible for saying which
/// applies rather than leaving it implied.
bool shouldAbort({required double net, required double abortLossMoney}) {
  if (abortLossMoney <= 0) return false;
  return net <= -abortLossMoney;
}

/// Clamps a requested rescue config to what the EA will actually honour, so
/// the confirm sheet shows the values that will really be used rather than
/// the ones that were asked for.
class RescueConfig {
  const RescueConfig({
    required this.hedgeRatio,
    required this.hedgeSlDistance,
    required this.netTargetMoney,
    required this.maxCycles,
    required this.abortLossMoney,
  });

  final double hedgeRatio;
  final double hedgeSlDistance;
  final double netTargetMoney;
  final int maxCycles;
  final double abortLossMoney;

  /// Whether the EA will stop this rescue on its own, or whether the trader
  /// is the only stop.
  bool get hasAutomaticAbort => abortLossMoney > 0;
}

RescueConfig clampRescueConfig({
  double hedgeRatio = 1.0,
  double hedgeSlDistance = 15.0,
  double netTargetMoney = 0,
  int maxCycles = 10,
  double abortLossMoney = 50,
  int maxCyclesCeiling = 10,
}) {
  return RescueConfig(
    // Never above 1.0: a hedge larger than the position it protects would
    // leave the pair net-reversed, which is the thing the ceiling exists to
    // prevent.
    hedgeRatio: hedgeRatio.clamp(0.01, 1.0).toDouble(),
    // Never 0: a hedge without a stop is never submitted.
    hedgeSlDistance: hedgeSlDistance < 0.01 ? 0.01 : hedgeSlDistance,
    // Deliberately unclamped, and may be negative: "get me out at -50
    // instead of -200" is the honest and most achievable ask.
    netTargetMoney: netTargetMoney,
    maxCycles: maxCycles.clamp(1, maxCyclesCeiling),
    abortLossMoney: abortLossMoney < 0 ? 0 : abortLossMoney,
  );
}
