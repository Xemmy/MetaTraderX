/**
 * Deploys a Strategy X price-range grid: the EA splits [rangeStart, rangeEnd]
 * into `gridLevels` evenly spaced legs, sizes each leg from an even split of
 * `totalRiskPercent`, and attaches `outerSL` to every leg as a hard
 * disaster-backup stop (CLAUDE.md: "the EA must reject any order sent
 * without a Stop Loss"). `totalRiskPercent` is additionally checked against
 * the bridge's own account-risk ceiling in `risk/gridRiskGuard.ts` before
 * this ever reaches the EA -- independent of the EA's own hard lot cap.
 */
export const deployStrategyXSchema = {
  $id: "DEPLOY_STRATEGY_X",
  type: "object",
  additionalProperties: false,
  required: ["deployId", "symbol", "rangeStart", "rangeEnd", "gridLevels", "outerSL", "totalRiskPercent"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    rangeStart: { type: "number", exclusiveMinimum: 0 },
    rangeEnd: { type: "number", exclusiveMinimum: 0 },
    gridLevels: { type: "integer", minimum: 2, maximum: 100 },
    outerSL: { type: "number", exclusiveMinimum: 0 },
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 100 },
  },
} as const;
