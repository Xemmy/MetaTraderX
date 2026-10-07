/**
 * Deploys Strategy N Night Scalp: a mean-reversion scalp that only trades
 * the quiet late-US / Asian session (mt5_ea/StrategyN_NightScalp.mqh). Like
 * DEPLOY_STRATEGY_Z_VWAP it arms a standing per-symbol watcher rather than a
 * fixed set of legs -- the EA evaluates Bollinger/RSI extremes on every
 * closed candle inside the session window, gated by a spread ceiling and an
 * ADX "is it ranging" ceiling. Unlike Z the deploy is persisted on the EA and
 * survives restarts, so it only ends on STOP_STRATEGY_DEPLOY.
 *
 * Every optional field falls back to the EA's own InpNs* default when
 * omitted, so an older app can deploy with just the required three.
 * `totalRiskPercent` is per trade and capped tighter than Z's 20 (5) because
 * a night scalper fires repeatedly; it is also checked against the bridge's
 * account-risk ceiling in `risk/gridRiskGuard.ts`'s `checkGridRisk`.
 */
export const deployStrategyNNightScalpSchema = {
  $id: "DEPLOY_STRATEGY_N_NIGHT_SCALP",
  type: "object",
  additionalProperties: false,
  required: ["deployId", "symbol", "totalRiskPercent"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 5 },
    /** Signal timeframe. Scalping only -- anything slower is Strategy S's job. */
    timeframe: { type: "string", enum: ["M1", "M5", "M15"] },
    /**
     * Session window in GMT hours, start inclusive / end exclusive. The
     * window may wrap past midnight (21 -> 2). start == end is rejected by
     * the EA (an empty or 24h window is never what a night scalp wants).
     */
    sessionStartHourGmt: { type: "integer", minimum: 0, maximum: 23 },
    sessionEndHourGmt: { type: "integer", minimum: 0, maximum: 23 },
    /** No new entry while the live spread exceeds this. Fails closed: an unreadable spread blocks entry. */
    maxSpreadPips: { type: "number", exclusiveMinimum: 0, maximum: 10 },
    takeProfitPips: { type: "number", exclusiveMinimum: 0, maximum: 100 },
    /** Hard broker-side SL distance = ATR(14) on the signal timeframe * this. */
    stopLossAtrMult: { type: "number", exclusiveMinimum: 0, maximum: 10 },
    maxTradesPerSession: { type: "integer", minimum: 1, maximum: 20 },
    /** Entries only while ADX(14) is below this, i.e. the market is ranging. */
    adxMax: { type: "number", exclusiveMinimum: 0, maximum: 60 },
    /** Opt-in Chandelier ATR trailing stop for this deploy's positions, same as DEPLOY_STRATEGY_Z_VWAP's. */
    trailingStop: { type: "boolean" },
  },
} as const;
