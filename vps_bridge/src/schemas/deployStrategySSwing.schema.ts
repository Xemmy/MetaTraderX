/**
 * Deploys Strategy S Swing: a trend-following swing strategy
 * (mt5_ea/StrategyS_Swing.mqh). D1 EMA50/EMA200 alignment plus a D1 ADX
 * floor define the trend; an H4 pullback to EMA20 that closes back in the
 * trend's direction is the entry. One position per deploy, held for days, so
 * the deploy is persisted on the EA and survives restarts -- it only ends on
 * STOP_STRATEGY_DEPLOY.
 *
 * Every optional field falls back to the EA's own InpSw* default when
 * omitted. `totalRiskPercent` is checked against the bridge's account-risk
 * ceiling in `risk/gridRiskGuard.ts`'s `checkGridRisk`.
 */
export const deployStrategySSwingSchema = {
  $id: "DEPLOY_STRATEGY_S_SWING",
  type: "object",
  additionalProperties: false,
  required: ["deployId", "symbol", "totalRiskPercent"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 5 },
    /** TP distance = SL distance * this. */
    rewardRiskRatio: { type: "number", exclusiveMinimum: 0, maximum: 10 },
    /** SL distance floor = ATR(14) on H4 * this (the pullback bar's extreme may push it further). */
    atrSlMultiplier: { type: "number", exclusiveMinimum: 0, maximum: 10 },
    /** Entries only while D1 ADX(14) is at or above this, i.e. a real trend exists. */
    adxMin: { type: "number", exclusiveMinimum: 0, maximum: 60 },
    /** Force-close at market once a position has been open this many days. */
    maxHoldDays: { type: "integer", minimum: 1, maximum: 60 },
    /** Opt-in Chandelier ATR trailing stop for this deploy's position, same as DEPLOY_STRATEGY_Z_VWAP's. */
    trailingStop: { type: "boolean" },
  },
} as const;
