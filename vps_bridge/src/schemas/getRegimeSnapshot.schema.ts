/**
 * Pre-trade market-analysis request (Smart Strategy Recommendation Engine):
 * "for `symbol`, is the market ranging or trending right now, and should I
 * deploy Strategy X (Grid) or Strategy Y (Pullback)?".
 *
 * Answered entirely by the bridge from its own cached MARKET_REGIME for the
 * requesting account (wsServer.ts's lastMarketRegimeByAccount) -- never
 * forwarded to the EA, so it costs the MT5 terminal nothing and can be
 * fired on every screen open. Read-only: it carries no order fields and
 * results in no trading command.
 *
 * `symbol` uses the same 1-16 character bound as every other symbol field
 * here (executeOrder/deployStrategyX) and is NOT case-normalized -- broker
 * symbol suffixes are case-sensitive (e.g. Exness "XAUUSDm").
 */
export const getRegimeSnapshotSchema = {
  $id: "GET_REGIME_SNAPSHOT",
  type: "object",
  additionalProperties: false,
  required: ["symbol"],
  properties: {
    symbol: { type: "string", minLength: 1, maxLength: 16 },
  },
} as const;
