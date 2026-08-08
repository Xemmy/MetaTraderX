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
  final double? harvestMoney;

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
        if (netTargetMoney != null) 'netTargetMoney': netTargetMoney,
        if (maxCycles != null) 'maxCycles': maxCycles,
        if (abortLossMoney != null) 'abortLossMoney': abortLossMoney,
      };
}
