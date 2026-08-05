/**
 * Deploys Strategy Z VWAP: a XAUUSD-oriented (but symbol-agnostic) scalp
 * that fades extreme moves away from the day's VWAP back toward it. Unlike
 * DEPLOY_STRATEGY_X this arms a standing per-symbol watcher on the EA
 * (mt5_ea/StrategyZ_VWAP.mqh) rather than placing a fixed set of legs --
 * the EA keeps evaluating the entry signal on every closed candle until
 * restarted.
 *
 * `atrMultiplier`/`timeExitCandles` are both optional -- the EA falls back
 * to its own InpZVwapDefaultAtrMultiplier/InpZVwapDefaultTimeExitCandles
 * when omitted. `totalRiskPercent` is checked against the bridge's own
 * account-risk ceiling in `risk/gridRiskGuard.ts`'s `checkGridRisk` before
 * this ever reaches the EA, same as DEPLOY_STRATEGY_X, and additionally
 * gated by the High-Frequency Risk Guard (`risk/zVwapRiskGuard.ts`): three
 * consecutive realized losses on this strategy for an account in one server
 * day blocks further deploys until midnight.
 */
export const deployStrategyZVwapSchema = {
  $id: "DEPLOY_STRATEGY_Z_VWAP",
  type: "object",
  additionalProperties: false,
  required: ["deployId", "symbol", "totalRiskPercent"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 20 },
    atrMultiplier: { type: "number", exclusiveMinimum: 0, maximum: 10 },
    timeExitCandles: { type: "integer", minimum: 1, maximum: 50 },
    /**
     * Opt-in Chandelier ATR trailing stop for this deploy's positions
     * (mt5_ea's UpdateChandelierTrail). Armed for the whole deploy, so
     * whichever legs actually fill get trailed as soon as they exist. The
     * ATR period/multiplier/timeframe are EA inputs, not per-deploy.
     */
    trailingStop: { type: "boolean" },
  },
} as const;
