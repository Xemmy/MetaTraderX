/**
 * A standing rule (not one-shot): every position this EA owns older than
 * maxMinutesOpen gets force-closed on its own, independently of every other
 * position's age or the basket's total profit. The EA independently rejects
 * enabling this without a positive maxMinutesOpen.
 */
export const setTimeExitRuleSchema = {
  $id: "SET_TIME_EXIT_RULE",
  type: "object",
  additionalProperties: false,
  required: ["enabled"],
  properties: {
    enabled: { type: "boolean" },
    maxMinutesOpen: { type: "number", exclusiveMinimum: 0 },
  },
} as const;
