/// Mirrors vps_bridge/src/schemas/rescueHedge.schema.ts.
///
/// A hedge does not reduce a loss. When it fills, combined P&L is FROZEN
/// roughly where it already was, minus the entry spread, minus the second
/// leg's commission, minus both legs' swap for as long as they stay open.
/// It only improves if the harvest cycles bank more than those costs, which
/// needs the market to oscillate. Any UI built on this must show the
/// current loss beside the target rather than promising a recovery.
enum RescueMode {
  /// Adopt the position and open the first hedge.
  arm('ARM'),

  /// Stop managing, leave both positions untouched. Leaves a hedge open
  /// with nothing watching it.
  release('RELEASE'),

  /// Close the hedge, restoring the pre-rescue state.
  flattenHedge('FLATTEN_HEDGE'),

  /// Close both sides now.
  flattenBoth('FLATTEN_BOTH');

  const RescueMode(this.wireValue);

  final String wireValue;
}

/// Arms or ends a Rescue Hedge on one position.
///
/// There is deliberately no side and no volume field: both are derived
/// EA-side from the host position, so no message this class can build will
/// ask the EA to add to the losing side or to open a hedge bigger than the
/// position it protects. [hedgeRatio] is capped at 1.0 for the same reason.
class RescueHedgePayload {
  const RescueHedgePayload({
    required this.mode,
    required this.ticket,
    this.rescueId,
    this.hedgeRatio,
    this.hedgeSlDistance,
    this.harvestMoney,
    this.harvestGiveBackPct,
    this.deleverage,
    this.deleverageReinvestPct,
    this.netTargetMoney,
    this.maxCycles,
    this.abortLossMoney,
  });

  final RescueMode mode;
  final int ticket;
  final String? rescueId;

  /// Hedge size as a fraction of the host's volume. 1.0 is a full freeze.
  final double? hedgeRatio;

  /// Stop distance for each hedge leg, as a price distance in the symbol's
  /// own quote currency (e.g. USD for XAUUSD). A distance, never a price.
  final double? hedgeSlDistance;

  /// Account-currency profit at which a hedge leg is worth banking.
  ///
  /// A FLOOR that arms [harvestGiveBackPct], not a take-profit: reaching it
  /// does not close the hedge. Null or 0 leaves the EA's Chandelier trail as
  /// the only harvest timing.
  final double? harvestMoney;

  /// Percent of the hedge's peak floating profit that, once given back,
  /// banks it -- but never below [harvestMoney]. The trail stays armed
  /// underneath as the outer stop, so a one-way move still runs.
  final double? harvestGiveBackPct;

  /// Spend banked profit permanently retiring part of the host position.
  ///
  /// This REALIZES a proportional slice of the loss. It is the only thing
  /// here that makes the position smaller rather than merely frozen, and any
  /// UI offering it has to say that plainly rather than presenting it as
  /// free progress.
  final bool? deleverage;

  /// Percent of each banked harvest spent on that shave; the rest is
  /// reserved as realized equity.
  final double? deleverageReinvestPct;

  /// Combined net at which both sides close. 0 = flat. May be negative --
  /// "get me out at -50 instead of -200" is often the achievable ask.
  final double? netTargetMoney;

  final int? maxCycles;

  /// Combined-loss abort. Null or 0 means no automatic abort at all, in
  /// which case the trader is the only stop.
  final double? abortLossMoney;

  Map<String, Object?> toJson() => {
        'mode': mode.wireValue,
        'ticket': ticket,
        if (rescueId != null) 'rescueId': rescueId,
        if (hedgeRatio != null) 'hedgeRatio': hedgeRatio,
        if (hedgeSlDistance != null) 'hedgeSlDistance': hedgeSlDistance,
        if (harvestMoney != null) 'harvestMoney': harvestMoney,
        if (harvestGiveBackPct != null) 'harvestGiveBackPct': harvestGiveBackPct,
        if (deleverage != null) 'deleverage': deleverage,
        if (deleverageReinvestPct != null) 'deleverageReinvestPct': deleverageReinvestPct,
        if (netTargetMoney != null) 'netTargetMoney': netTargetMoney,
        if (maxCycles != null) 'maxCycles': maxCycles,
        if (abortLossMoney != null) 'abortLossMoney': abortLossMoney,
      };
}
