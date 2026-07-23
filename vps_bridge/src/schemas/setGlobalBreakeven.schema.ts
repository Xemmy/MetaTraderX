/** Toggles the EA's GlobalBreakevenManager on/off at runtime. */
export const setGlobalBreakevenSchema = {
  $id: "SET_GLOBAL_BREAKEVEN",
  type: "object",
  additionalProperties: false,
  required: ["enabled"],
  properties: {
    enabled: { type: "boolean" },
  },
} as const;
