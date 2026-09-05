/// Deploys a flat-step Dollar-Cost-Averaging ladder (matches vps_bridge's
/// DEPLOY_STRATEGY_DCA schema, src/schemas/deployStrategyDca.schema.ts, and
/// mt5_ea/StrategyAveragingLadder.mqh). A one-shot manual deploy, like
/// [DeployStrategyXPayload] -- NOT a standing watcher like
/// [DeployStrategyTrendPayload]/Z VWAP/Envelopes: the trader picks a symbol,
/// direction and entry price, and the EA pre-places a whole ladder of legs
/// against that direction and manages it to completion.
///
/// This deliberately has NO lotMultiplier-equivalent field -- adding one
/// would turn this into [DeployStrategyMartingalePayload], a distinct, more
/// aggressive sibling with its own dedicated command. The bridge schema is
/// additionalProperties:false, so a payload that included a `lotMultiplier`
/// key would be rejected outright, not silently ignored: "DCA legs are never
/// multiplied" is a wire-level guarantee, not just a naming convention.
///
/// Unlike Martingale, there is no requirement tying [slDistancePips] to
/// [stepDistancePips] -- DCA's entire point is that multiple legs can be
/// open simultaneously, averaging the position's entry price down as price
/// moves against it.
///
/// Every field except [trailingStop] is required: unlike the standing
/// watchers, there are no EA-side defaults here -- this is a manual deploy
/// and every parameter is the trader's explicit choice.
class DeployStrategyDcaPayload {
  const DeployStrategyDcaPayload({
    required this.deployId,
    required this.symbol,
    required this.direction,
    required this.entryPrice,
    required this.totalRiskPercent,
    required this.maxAdds,
    required this.stepDistancePips,
    required this.slDistancePips,
    required this.takeProfitPips,
    this.trailingStop = false,
  });

  final String deployId;
  final String symbol;

  /// 'BUY' or 'SELL'.
  final String direction;

  /// Anchors level 0 of the ladder.
  final double entryPrice;

  /// TOTAL risk across every leg of the ladder, not per-leg -- the EA
  /// divides it evenly across [maxAdds] legs. Matches Strategy X Grid's
  /// ceiling (0-20%), since flat sizing carries no multiplied worst-case leg
  /// the way Martingale's does.
  final double totalRiskPercent;

  /// Total legs in the ladder, INCLUDING the initial entry.
  final int maxAdds;

  /// Price distance, in pips, between consecutive legs, against [direction].
  final double stepDistancePips;

  /// Every leg's own stop loss distance in pips, from that leg's own entry
  /// price.
  final double slDistancePips;

  /// Distance, in pips, beyond the ladder's volume-weighted average open
  /// price at which the EA closes every open leg and cancels every resting
  /// pending order for this deploy.
  final double takeProfitPips;

  /// Opt-in Chandelier ATR trailing stop for this deploy's positions -- same
  /// deployId-keyed registry every other strategy uses.
  final bool trailingStop;

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        'symbol': symbol,
        'direction': direction,
        'entryPrice': entryPrice,
        'totalRiskPercent': totalRiskPercent,
        'maxAdds': maxAdds,
        'stepDistancePips': stepDistancePips,
        'slDistancePips': slDistancePips,
        'takeProfitPips': takeProfitPips,
        if (trailingStop) 'trailingStop': true,
      };
}
