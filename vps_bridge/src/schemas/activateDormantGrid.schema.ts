/**
 * "Trade Anyway" for a grid the EA has already parked: activates a
 * Dormant/Pending Strategy X deploy immediately, placing every leg instead
 * of waiting for price to reach the range and ADX to drop back below
 * threshold (StrategyXGrid.mqh's DormantGridUpdate).
 *
 * Distinct from DEPLOY_STRATEGY_X's `overrideGuard`: that one overrides a
 * guard on a deploy the bridge is about to *reject*, whereas this one acts
 * on a deploy that was already accepted and registered EA-side. Whether the
 * orderId names a live grid, and whether that grid is actually dormant, are
 * EA-side checks -- this schema only enforces the envelope shape.
 */
export const activateDormantGridSchema = {
  $id: "ACTIVATE_DORMANT_GRID",
  type: "object",
  additionalProperties: false,
  required: ["orderId"],
  properties: {
    orderId: { type: "string", minLength: 1, maxLength: 64 },
  },
} as const;
