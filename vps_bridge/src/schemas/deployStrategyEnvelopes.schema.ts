/**
 * Deploys Strategy Envelopes: a Moving Average Envelopes mean-reversion
 * scalp that fades a price touch/cross of the MA +/- deviationPercent% band
 * back toward the MA. Like DEPLOY_STRATEGY_Z_VWAP (and unlike
 * DEPLOY_STRATEGY_X) this arms a standing per-symbol watcher on the EA
 * (mt5_ea/StrategyEnvelopes.mqh) rather than placing a fixed set of legs --
 * the EA keeps evaluating the entry signal on every closed candle until
 * restarted.
 *
 * `maPeriod`/`deviationPercent`/`timeExitCandles` are all optional -- the EA
 * falls back to its own InpEnvelopesDefaultMaPeriod/
 * InpEnvelopesDefaultDeviationPercent/InpEnvelopesDefaultTimeExitCandles
 * when omitted. `totalRiskPercent` is checked against the bridge's own
 * account-risk ceiling in `risk/gridRiskGuard.ts`'s `checkGridRisk` before
 * this ever reaches the EA, same as DEPLOY_STRATEGY_X/DEPLOY_STRATEGY_Z_VWAP.
 */
export const deployStrategyEnvelopesSchema = {
  $id: "DEPLOY_STRATEGY_ENVELOPES",
  type: "object",
  additionalProperties: false,
  required: ["deployId", "symbol", "totalRiskPercent"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 20 },
    maPeriod: { type: "integer", minimum: 2, maximum: 500 },
    deviationPercent: { type: "number", exclusiveMinimum: 0, maximum: 10 },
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
