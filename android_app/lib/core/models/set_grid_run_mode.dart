/// "Let it run": changes how one live Scalp Grid cycle is allowed to end
/// (matches vps_bridge's SET_GRID_RUN_MODE schema,
/// src/schemas/setGridRunMode.schema.ts).
///
/// [giveBackEnabled] false suspends that grid's give-back lock, so the cycle
/// runs on to its own profit target (or the outer SL) instead of banking a
/// percentage off the peak -- what the trader reaches for when the lock keeps
/// closing cycles for less than they are worth. [trailingStop] true arms the
/// EA's Chandelier ATR trail for the grid, so whatever legs are open get a
/// stop that only ever tightens.
///
/// Scoped strictly to the one grid named by [orderId] (its deployId) -- never
/// account-wide, never broadcast. The EA holds this as a flag rather than by
/// rewriting the deploy's give-back percent, so re-enabling restores the
/// original setting, and the mode survives a recycle into the next cycle.
class SetGridRunModePayload {
  const SetGridRunModePayload({
    required this.orderId,
    required this.giveBackEnabled,
    required this.trailingStop,
  });

  final String orderId;
  final bool giveBackEnabled;
  final bool trailingStop;

  Map<String, Object?> toJson() => {
        'orderId': orderId,
        'giveBackEnabled': giveBackEnabled,
        'trailingStop': trailingStop,
      };
}
