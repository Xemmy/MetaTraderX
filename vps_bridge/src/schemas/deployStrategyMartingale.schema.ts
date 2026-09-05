/**
 * Deploys a bounded Martingale averaging ladder: the EA pre-places
 * `maxSteps` legs (the initial entry plus resting pending orders behind it,
 * see mt5_ea/StrategyAveragingLadder.mqh) on one side (`direction`), each
 * `stepDistancePips` further from `entryPrice`, sized `lotMultiplier` times
 * larger than the one before it.
 *
 * This is a deliberately BOUNDED variant, not classic uncapped doubling --
 * see mt5_ea/StrategyAveragingLadder.mqh's header for the full reconciliation
 * with docs/STRATEGY_PLAYBOOK.md's "this repo's grid is not martingale"
 * stance and RescueHedge.mqh's "the EA never averages down" invariant. Three
 * independent ceilings keep it bounded:
 *   1. `lotMultiplier` is capped well under classic doubling (2.0).
 *   2. `maxSteps` hard-caps the leg count.
 *   3. `totalRiskPercent` hard-caps total basket exposure -- the EA's
 *      risk-budget cutoff (same mechanism StrategyXGrid.mqh's
 *      PlaceGridLevels already uses) simply stops placing legs once
 *      cumulative worst-case loss would exceed it, even if `maxSteps`
 *      hasn't been reached yet.
 *
 * `slDistancePips` MUST be <= `stepDistancePips`: this is what makes "after
 * each LOSING leg" structurally true rather than just a name -- a leg's own
 * stop loss is guaranteed to fire at or before price reaches the next level,
 * so the next, larger leg is never live at the same time as the smaller one
 * it follows. A payload violating this ordering is rejected by the EA, not
 * silently clamped.
 *
 * Every leg carries its own stop loss (CLAUDE.md: "the EA must reject any
 * order sent without a Stop Loss") -- there is no stop-less path anywhere in
 * this EA, and this strategy is no exception.
 *
 * `totalRiskPercent` is additionally checked against the bridge's own
 * account-risk ceiling in `risk/averagingRiskGuard.ts`'s checkMartingaleRisk
 * before this ever reaches the EA, same as every other deploy message. Note
 * its ceiling here (10%) is HALF of Strategy X Grid's (20%), given
 * multiplied sizing makes the worst-case leg materially larger than a flat
 * one for the same total risk budget.
 *
 * This is a one-shot manual deploy, like DEPLOY_STRATEGY_X -- NOT a standing
 * auto-entry watcher like DEPLOY_STRATEGY_TREND/Z_VWAP/ENVELOPES. There is
 * deliberately no market-regime gate: the trader is arming this explicitly
 * and takes full responsibility for when.
 */
export const deployStrategyMartingaleSchema = {
  $id: "DEPLOY_STRATEGY_MARTINGALE",
  type: "object",
  additionalProperties: false,
  required: [
    "deployId",
    "symbol",
    "direction",
    "entryPrice",
    "totalRiskPercent",
    "lotMultiplier",
    "maxSteps",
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
     * divides it across `maxSteps` before applying `lotMultiplier`, then
     * runs the risk-budget cutoff described above. Half of Strategy X
     * Grid's ceiling (20%) given multiplied sizing.
     */
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 10 },
    /**
     * Per-leg lot size multiplier applied after each losing leg. Must
     * genuinely multiply (>1.0, enforced as >=1.1 so a rounding-adjacent
     * value can't sneak through as a no-op) and is hard-capped at 3.0 --
     * deliberately under classic doubling (2.0x is already aggressive; 3.0x
     * is the outer bound the EA will accept, not a recommendation).
     */
    lotMultiplier: { type: "number", minimum: 1.1, maximum: 3.0 },
    /**
     * Total legs in the ladder, INCLUDING the initial entry. Bounded at 10
     * to match the EA's MARTINGALE_MAX_STEPS array bound
     * (mt5_ea/StrategyAveragingLadder.mqh).
     */
    maxSteps: { type: "integer", minimum: 2, maximum: 10 },
    /** Price distance, in pips, between consecutive legs, against `direction`. */
    stepDistancePips: { type: "number", exclusiveMinimum: 0 },
    /**
     * Every leg's own stop loss distance in pips, from that leg's own entry
     * price -- NOT a single shared stop like Strategy X Grid's `outerSL`.
     * MUST be <= stepDistancePips (see header comment); the EA rejects a
     * deploy that violates this rather than clamping it.
     */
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
