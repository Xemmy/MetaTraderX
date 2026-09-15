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
/// far -- on BOTH legs -- plus everything still floating on both.
///
/// [realizedHostPnl] is what keeps this honest once the host can be
/// partially closed, by a deleverage shave or by hand. Such a close removes
/// floating loss from [hostFloating]; if the realized side of the same close
/// were not added back, the net would jump upward by exactly the amount
/// closed and report progress nobody made -- straight into [shouldClose].
/// It defaults to 0 so a caller with no host closes reads unchanged.
double rescueNet({
  required double bankedProfit,
  required double hostFloating,
  required double hedgeFloating,
  double realizedHostPnl = 0,
}) =>
    bankedProfit + realizedHostPnl + hostFloating + hedgeFloating;

/// Whether the rescue has reached its target and should close both sides.
bool shouldClose({required double net, required double netTarget}) => net >= netTarget;

/// Whether the optional combined-loss abort has tripped.
///
/// Mirrors `RescueCheckAbort` in mt5_ea/RescueHedge.mqh: the limit is
/// measured as DETERIORATION SINCE ARM -- [net] minus [baselineNet] -- not
/// as the absolute net. A rescue is armed precisely because the host is
/// already losing (the EA's own worked example is a position at -200), so
/// [net] starts at that loss; comparing it raw against the shipped 50
/// default tripped the abort on every rescue whose host was down more than
/// 50 the instant it armed. [baselineNet] defaults to 0 so a caller that
/// genuinely measures from flat reads unchanged.
///
/// [abortLossMoney] of 0 means no automatic abort at all -- the trader is
/// the only stop. The EA's shipped default is 50, not 0: a whipsaw market
/// can otherwise spend the entire cycle-budget ceiling as realized hedge
/// losses before that cap ever engages. This returns false only when
/// [abortLossMoney] is 0, and the UI is responsible for saying which
/// applies rather than leaving it implied.
bool shouldAbort({required double net, required double abortLossMoney, double baselineNet = 0}) {
  if (abortLossMoney <= 0) return false;
  return (net - baselineNet) <= -abortLossMoney;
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

/// Whether the give-back ratchet should bank the hedge right now.
///
/// Mirrors the `RESCUE_HEDGE_OPEN` branch of `RescueEvaluate` in
/// mt5_ea/RescueHedge.mqh, which in turn takes its shape from the grid's
/// `GridCycleExitCheck`: a peak, a give-back percentage, and an arm-level
/// FLOOR.
///
/// The floor is the part worth stating twice. Without it, a hedge that
/// peaked at 80 banks at 52 on a 35% give-back even when the trader asked to
/// bank no less than 25 -- the ratchet would hand back more than the number
/// it was armed on. So both conditions must hold: the give-back is reached
/// AND the leg is still at or above [harvestMoney].
///
/// Returns false when either [harvestMoney] or [giveBackPct] is 0, which is
/// how the EA is told to leave its Chandelier trail as the only harvest
/// timing -- the behaviour before the ratchet existed.
bool shouldHarvestHedge({
  required double hedgeFloating,
  required double hedgePeak,
  required double harvestMoney,
  required double giveBackPct,
}) {
  if (harvestMoney <= 0 || giveBackPct <= 0) return false;
  // Arming is a latch on the PEAK, not on the current value: a leg that got
  // there and came back is still armed.
  if (hedgePeak < harvestMoney) return false;
  final giveBack = hedgePeak * (giveBackPct / 100.0);
  if (hedgePeak - hedgeFloating < giveBack) return false;
  // THE FLOOR.
  return hedgeFloating >= harvestMoney;
}

/// Lots of the host that banked [cash] can permanently retire, given the
/// loss the host is currently carrying.
///
/// Mirrors `RescueDeleverageUpdate` in mt5_ea/RescueHedge.mqh, which takes
/// its arithmetic from `ProfitCycle.mqh` -- the same problem solved the same
/// way, deliberately, so the two cannot drift:
///
///     shave = hostVolume * cash / floatingLoss
///
/// Returns 0 in three distinct "do nothing" cases, all of which mean *hold
/// the cash*, never *round up*:
///   - the host is not losing, so there is nothing to amortize;
///   - the cash buys less than one lot step (the BUFFER RULE) -- rounding up
///     to [volumeMin] would realize more loss than the harvest funded;
///   - there is no cash or no position.
///
/// The FINAL-CLOSE RULE is the one exception, and it returns the whole
/// remainder: a position never reaches 0.00 lots, so without it the last
/// sub-minimum stub would be unshaveable forever. It only fires when the
/// cash covers that remainder's entire share of the loss.
double shaveVolume({
  required double hostVolume,
  required double hostFloating,
  required double cash,
  required double volumeMin,
  required double volumeStep,
}) {
  if (hostVolume <= 0 || cash <= 0) return 0;

  // Positive when the host is losing, which is the only time a shave means
  // anything. A host in profit is held, not closed -- nobody asked us to
  // close a winner.
  final floatingLoss = -hostFloating;
  if (floatingLoss <= 0) return 0;

  final rawVolume = hostVolume * cash / floatingLoss;

  // FINAL-CLOSE RULE.
  if (hostVolume <= volumeMin + 1e-8 && rawVolume >= hostVolume - 1e-8) {
    return hostVolume;
  }

  // BUFFER RULE: normalizeVolume rounds DOWN and returns below the minimum
  // rather than rounding up to it.
  final normalized = normalizeVolume(rawVolume, volumeMin: volumeMin, volumeStep: volumeStep);
  if (normalized < volumeMin) return 0;
  return normalized > hostVolume ? hostVolume : normalized;
}

/// The loss a shave of [shaveVol] actually converts from floating to
/// realized -- its proportional share of what the host is carrying.
///
/// This is the number that must come back out of the credit buffer, and the
/// number the EA books as `realizedHostPnl` so the rescue's net stays
/// continuous across a shave. A shave makes the position SMALLER; it must
/// never make the net look BIGGER.
double shaveLossRealized({
  required double hostVolume,
  required double hostFloating,
  required double shaveVol,
}) {
  if (hostVolume <= 0 || shaveVol <= 0) return 0;
  final floatingLoss = -hostFloating;
  if (floatingLoss <= 0) return 0;
  return floatingLoss * shaveVol / hostVolume;
}
