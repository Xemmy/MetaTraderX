/**
 * Deploys a Strategy X price-range grid: the EA splits [rangeStart, rangeEnd]
 * into `gridLevels` evenly spaced legs, all on the same side (`direction`),
 * sizes each leg for equal dollar risk (not equal lots -- each level's
 * distance to the single shared `outerSL` differs, so an even lot split
 * would give each level a different actual risk), and attaches `outerSL` to
 * every leg as a hard disaster-backup stop (CLAUDE.md: "the EA must reject
 * any order sent without a Stop Loss").
 *
 * `direction` is required and applies to every level uniformly -- a BUY
 * leg's stop must sit below its entry and a SELL leg's must sit above, so a
 * single shared `outerSL` can only ever be valid for one side. The EA
 * additionally rejects any deploy whose `outerSL` isn't strictly beyond the
 * whole range on the correct side for `direction` (below the range for BUY,
 * above it for SELL).
 *
 * `totalRiskPercent` is additionally checked against the bridge's own
 * account-risk ceiling in `risk/gridRiskGuard.ts` before this ever reaches
 * the EA -- independent of the EA's own hard lot cap.
 *
 * `tp1`/`tp2`/`tp3` are an optional three-level exit ladder (see
 * ModifySlTpPayload-style comment in types.ts): each is just a positive
 * price at the schema level -- the EA is the one that validates a given
 * price actually clears every entry in its bucket for `direction`, same as
 * `outerSL`.
 */
export const deployStrategyXSchema = {
  $id: "DEPLOY_STRATEGY_X",
  type: "object",
  additionalProperties: false,
  required: ["deployId", "symbol", "direction", "rangeStart", "rangeEnd", "gridLevels", "outerSL", "totalRiskPercent"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    direction: { type: "string", enum: ["BUY", "SELL"] },
    rangeStart: { type: "number", exclusiveMinimum: 0 },
    rangeEnd: { type: "number", exclusiveMinimum: 0 },
    gridLevels: { type: "integer", minimum: 2, maximum: 20 },
    outerSL: { type: "number", exclusiveMinimum: 0 },
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 20 },
    tp1: { type: "number", exclusiveMinimum: 0 },
    tp2: { type: "number", exclusiveMinimum: 0 },
    tp3: { type: "number", exclusiveMinimum: 0 },
    /**
     * Names one guard the trader has deliberately chosen to override for
     * this deploy ("Trade Anyway"). Enumerated rather than free-form so an
     * unrecognised -- or capital-protection -- code is rejected here at the
     * boundary; risk/overridableGuards.ts re-checks it against the same
     * allow-list before honouring it. Every guard other than the one named
     * still runs.
     */
    overrideGuard: { type: "string", enum: ["MARKET_REGIME_TRENDING"] },
  },
} as const;
