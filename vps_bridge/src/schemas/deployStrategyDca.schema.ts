/**
 * Deploys a flat-step Dollar-Cost-Averaging ladder: the EA pre-places
 * `maxAdds` legs (the initial entry plus resting pending orders behind it,
 * see mt5_ea/StrategyAveragingLadder.mqh) on one side (`direction`), each
 * `stepDistancePips` further from `entryPrice`, ALL THE SAME SIZE.
 *
 * This deliberately has NO lotMultiplier-equivalent field -- adding one
 * would turn this into Martingale (DEPLOY_STRATEGY_MARTINGALE), a distinct,
 * more aggressive sibling with its own dedicated command and stricter
 * ordering rule. `additionalProperties: false` means a payload that
 * includes a `lotMultiplier` key is rejected outright at this boundary, not
 * silently ignored -- "DCA legs are never multiplied" is a wire-level
 * guarantee here, not just a naming convention.
 *
 * Unlike Martingale, there is NO requirement that `slDistancePips` be <=
 * `stepDistancePips` -- DCA's entire point is that multiple legs can be
 * open simultaneously, averaging the position's entry price down as price
 * moves against it, rather than one leg's stop clearing before the next
 * arms.
 *
 * Every leg still carries its own stop loss (CLAUDE.md: "the EA must reject
 * any order sent without a Stop Loss") -- there is no stop-less path
 * anywhere in this EA.
 *
 * `totalRiskPercent` is additionally checked against the bridge's own
 * account-risk ceiling in `risk/averagingRiskGuard.ts`'s checkDcaRisk before
 * this ever reaches the EA, same as every other deploy message. Its ceiling
 * (20%) matches Strategy X Grid's, since flat sizing carries no multiplied
 * worst-case leg the way Martingale's does.
 *
 * This is a one-shot manual deploy, like DEPLOY_STRATEGY_X -- NOT a standing
 * auto-entry watcher like DEPLOY_STRATEGY_TREND/Z_VWAP/ENVELOPES. There is
 * deliberately no market-regime gate: the trader is arming this explicitly
 * and takes full responsibility for when.
 */
export const deployStrategyDcaSchema = {
  $id: "DEPLOY_STRATEGY_DCA",
  type: "object",
  additionalProperties: false,
  required: [
    "deployId",
    "symbol",
    "direction",
    "entryPrice",
    "totalRiskPercent",
    "maxAdds",
    "stepDistancePips",
    "slDistancePips",
    "takeProfitPips",
  ],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    direction: { type: "string", enum: ["BUY", "SELL"] },
    entryPrice: { type: "number", exclusiveMinimum: 0 },
    /**
     * TOTAL risk across every leg of the ladder, not per-leg -- the EA
     * divides it evenly across `maxAdds` legs. Since every leg shares the
     * same `slDistancePips`, this naturally produces flat, equal lot sizes
     * with no further normalization needed.
     */
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 20 },
    /**
     * Total legs in the ladder, INCLUDING the initial entry. Bounded at 15
     * to match the EA's DCA_MAX_ADDS array bound
     * (mt5_ea/StrategyAveragingLadder.mqh).
     */
    maxAdds: { type: "integer", minimum: 1, maximum: 15 },
    /** Price distance, in pips, between consecutive legs, against `direction`. */
    stepDistancePips: { type: "number", exclusiveMinimum: 0 },
    /** Every leg's own stop loss distance in pips, from that leg's own entry price. */
    slDistancePips: { type: "number", exclusiveMinimum: 0 },
    /**
     * Distance, in pips, beyond the ladder's volume-weighted average open
     * price (across all currently-filled legs) at which the EA closes every
     * open leg and cancels every resting pending order for this deploy.
     * Re-resolved against the live average on every sweep, so it means the
     * same thing whether one leg has filled or all of them have.
     */
    takeProfitPips: { type: "number", exclusiveMinimum: 0 },
    /**
     * Opt-in Chandelier ATR trailing stop for this deploy's positions (see
     * mt5_ea's UpdateChandelierTrail), through the same deployId-keyed
     * registry every other strategy uses. ATR period/multiplier/timeframe
     * are EA inputs, not per-deploy.
     */
    trailingStop: { type: "boolean" },
  },
} as const;
