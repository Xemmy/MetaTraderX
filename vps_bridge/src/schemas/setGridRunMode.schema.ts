/**
 * Changes how ONE Scalp Grid cycle is allowed to end (see
 * SetGridRunModePayload in ./types.ts). orderId -- the grid's deployId -- is
 * required, because the rule is per grid; whether that deployId actually
 * names a live grid is validated by the EA, which owns the deploy registry.
 *
 * Both booleans are required rather than optional: this command replaces the
 * grid's run mode outright, and a half-specified payload would leave the app
 * and the EA disagreeing about whether the give-back lock is still live --
 * which is exactly the kind of ambiguity a protection toggle cannot afford.
 */
export const setGridRunModeSchema = {
  $id: "SET_GRID_RUN_MODE",
  type: "object",
  additionalProperties: false,
  required: ["orderId", "giveBackEnabled", "trailingStop"],
  properties: {
    orderId: { type: "string", minLength: 1, maxLength: 64 },
    giveBackEnabled: { type: "boolean" },
    trailingStop: { type: "boolean" },
  },
} as const;
