/**
 * Pre-read market-structure request (Multi-Timeframe Structure & POI Engine):
 * "for `symbol`, what does the current structural map look like -- macro
 * corridor, swing range, session extremes, and the points of interest between
 * them?".
 *
 * Answered entirely by the bridge from its own cached MTF_STRUCTURE for the
 * requesting account (wsServer.ts's lastMtfStructureByAccount) -- never
 * forwarded to the EA, so it costs the MT5 terminal nothing and can be fired
 * on every screen open, same stance as GET_REGIME_SNAPSHOT. Read-only: it
 * carries no order fields and results in no trading command.
 *
 * A re-run on a *different* timeframe preset cannot be served from that cache
 * and uses REQUEST_STRUCTURE_ANALYSIS instead, which is relayed to the EA.
 *
 * `symbol` uses the same 1-16 character bound as every other symbol field here
 * (executeOrder/deployStrategyX) and is NOT case-normalized -- broker symbol
 * suffixes are case-sensitive (e.g. Exness "XAUUSDm").
 */
export const getStructureSnapshotSchema = {
  $id: "GET_STRUCTURE_SNAPSHOT",
  type: "object",
  additionalProperties: false,
  required: ["symbol"],
  properties: {
    symbol: { type: "string", minLength: 1, maxLength: 16 },
  },
} as const;
