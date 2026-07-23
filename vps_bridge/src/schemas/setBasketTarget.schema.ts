/**
 * Arms/disarms an auto-flatten rule: once the basket's total floating profit
 * reaches targetMoney, the EA runs NUKE_ALL and disarms itself (one-shot --
 * re-send to arm it again for the next basket). The EA independently rejects
 * enabling this without a positive targetMoney.
 */
export const setBasketTargetSchema = {
  $id: "SET_BASKET_TARGET",
  type: "object",
  additionalProperties: false,
  required: ["enabled"],
  properties: {
    enabled: { type: "boolean" },
    targetMoney: { type: "number", exclusiveMinimum: 0 },
  },
} as const;
