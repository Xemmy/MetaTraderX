/**
 * Deploys Strategy Trend: a Donchian-channel breakout runner with
 * ATR-derived stops, volatility-targeted sizing and no take-profit. Like
 * DEPLOY_STRATEGY_Z_VWAP/DEPLOY_STRATEGY_ENVELOPES (and unlike
 * DEPLOY_STRATEGY_X) this arms a standing per-symbol watcher on the EA
 * (mt5_ea/StrategyTrend.mqh) rather than placing a fixed set of legs -- the
 * EA keeps evaluating the entry signal on every closed candle until
 * restarted.
 *
 * This is the only entry-taking strategy in the ecosystem that WANTS a
 * trending regime. Every other one (Grid, Z VWAP, Envelopes, the Profit
 * Cycle ladder) is a mean-reversion bet that a sustained directional move
 * breaks, which is why `risk/gridRiskGuard.ts`'s checkMarketRegimeForGrid
 * pauses grid deployment on a TRENDING verdict. `risk/trendRiskGuard.ts`'s
 * checkMarketRegimeForTrend is that guard's mirror image and gates this
 * message instead.
 *
 * Note there is deliberately NO take-profit field, and adding one would
 * break the strategy rather than tune it -- see mt5_ea/StrategyTrend.mqh's
 * "NO TAKE-PROFIT, DELIBERATELY" section for why. Exits are the opposite
 * Donchian channel, the opt-in Chandelier trail, and the always-present
 * ATR stop.
 *
 * Every field after `totalRiskPercent` is optional; the EA falls back to
 * its own InpTrend* input for each one it doesn't receive.
 * `totalRiskPercent` is checked against the bridge's own account-risk
 * ceiling in `risk/gridRiskGuard.ts`'s `checkGridRisk` before this ever
 * reaches the EA, same as every other deploy message.
 */
export const deployStrategyTrendSchema = {
  $id: "DEPLOY_STRATEGY_TREND",
  type: "object",
  additionalProperties: false,
  required: ["deployId", "symbol", "totalRiskPercent"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    /**
     * TOTAL risk across every pyramid unit, not per-unit: the EA divides it
     * by `maxUnits` to size each one. Raising maxUnits therefore never
     * raises total exposure.
     */
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 20 },
    /** Donchian lookback for the ENTRY channel. 20 is the classic breakout length. */
    entryPeriod: { type: "integer", minimum: 2, maximum: 500 },
    /**
     * Donchian lookback for the opposite-side EXIT channel. Must be shorter
     * than entryPeriod to be reachable before the hard stop -- the EA clamps
     * it to entryPeriod/2 rather than rejecting if it isn't.
     */
    exitPeriod: { type: "integer", minimum: 2, maximum: 500 },
    /** Hard stop distance in ATRs. 2.0 is the classic "2N" unit. */
    atrStopMultiple: { type: "number", exclusiveMinimum: 0, maximum: 10 },
    /**
     * Extra distance beyond the channel edge, in ATRs, that the candle close
     * must clear before the breakout counts. Exists because the bare N-bar
     * extreme is among the most stop-hunted prices on the chart. 0 disables
     * the buffer (the textbook rule).
     */
    breakoutBufferAtr: { type: "number", minimum: 0, maximum: 5 },
    /**
     * Pyramid unit cap. 1 (the default) means a single unit and no adds.
     * Bounded at 8 to match the EA's TREND_MAX_UNITS ticket array.
     */
    maxUnits: { type: "integer", minimum: 1, maximum: 8 },
    /**
     * ADX floor the deploy's own symbol/timeframe must clear for a breakout
     * to be taken -- the inverse of the grid's "only when ADX is low" gate.
     */
    minAdx: { type: "number", minimum: 0, maximum: 100 },
    /**
     * Opt-in Chandelier ATR trailing stop for this deploy's positions
     * (mt5_ea's UpdateChandelierTrail), through the same deployId-keyed
     * registry every other strategy uses. Strongly recommended here
     * specifically: with no take-profit, the trail is what converts a large
     * OPEN profit into a realized one without capping the run.
     */
    trailingStop: { type: "boolean" },
  },
} as const;
