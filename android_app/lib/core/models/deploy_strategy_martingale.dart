/// Deploys a bounded Martingale averaging ladder (matches vps_bridge's
/// DEPLOY_STRATEGY_MARTINGALE schema, src/schemas/deployStrategyMartingale.schema.ts,
/// and mt5_ea/StrategyAveragingLadder.mqh). A one-shot manual deploy, like
/// [DeployStrategyXPayload] -- NOT a standing watcher like
/// [DeployStrategyTrendPayload]/Z VWAP/Envelopes: the trader picks a symbol,
/// direction and entry price, and the EA pre-places a whole ladder of legs
/// against that direction and manages it to completion.
///
/// This is a deliberately BOUNDED variant, not classic uncapped doubling --
/// three independent ceilings keep it that way:
///   1. [lotMultiplier] is capped at 3.0 by the bridge schema, well under
///      classic doubling (2.0x).
///   2. [maxSteps] hard-caps the leg count (2-10).
///   3. [totalRiskPercent] hard-caps total basket exposure (0-10%, half of
///      Strategy X Grid's ceiling given multiplied sizing).
///
/// [slDistancePips] MUST be <= [stepDistancePips]: this is what makes "after
/// each LOSING leg" structurally true rather than just a name -- a leg's own
/// stop loss is guaranteed to fire at or before price reaches the next,
/// larger level, so the bigger leg is never live at the same time as the
/// smaller one it follows. The EA rejects a deploy that violates this rather
/// than silently clamping it.
///
/// Every field except [trailingStop] is required: unlike the standing
/// watchers, there are no EA-side defaults here -- this is a manual deploy
/// and every parameter is the trader's explicit choice.
class DeployStrategyMartingalePayload {
  const DeployStrategyMartingalePayload({
    required this.deployId,
    required this.symbol,
    required this.direction,
    required this.entryPrice,
    required this.totalRiskPercent,
    required this.lotMultiplier,
    required this.maxSteps,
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
  /// divides it across [maxSteps] before applying [lotMultiplier], then
  /// runs a risk-budget cutoff on top. Half of Strategy X Grid's ceiling
  /// given multiplied sizing.
  final double totalRiskPercent;

  /// Per-leg lot size multiplier applied after each losing leg. Must
  /// genuinely multiply (>1.0) and is hard-capped at 3.0 by the bridge
  /// schema, deliberately under classic doubling.
  final double lotMultiplier;

  /// Total legs in the ladder, INCLUDING the initial entry.
  final int maxSteps;

  /// Price distance, in pips, between consecutive legs, against [direction].
  final double stepDistancePips;

  /// Every leg's own stop loss distance in pips, from that leg's own entry
  /// price -- NOT a single shared stop like Strategy X Grid's `outerSL`.
  /// Must be <= [stepDistancePips].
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
        'lotMultiplier': lotMultiplier,
        'maxSteps': maxSteps,
        'stepDistancePips': stepDistancePips,
        'slDistancePips': slDistancePips,
        'takeProfitPips': takeProfitPips,
        if (trailingStop) 'trailingStop': true,
      };
}
