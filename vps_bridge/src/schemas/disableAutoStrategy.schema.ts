/** Disarms the EA's autonomous entry logic (Dashboard Auto-Strategy toggle) and clears any in-flight staggered execution queue. No fields. */
export const disableAutoStrategySchema = {
  $id: "DISABLE_AUTO_STRATEGY",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
