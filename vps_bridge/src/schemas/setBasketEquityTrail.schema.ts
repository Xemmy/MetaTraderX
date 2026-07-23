/**
 * Tracks the basket's floating-profit high-water mark while armed; once
 * profit has been positive and then gives back trailMoney from that peak,
 * the EA runs NUKE_ALL and disarms itself (one-shot, same as
 * SET_BASKET_TARGET). The Chandelier trail's "only ever tighten" logic,
 * applied to basket money instead of a single position's price.
 */
export const setBasketEquityTrailSchema = {
  $id: "SET_BASKET_EQUITY_TRAIL",
  type: "object",
  additionalProperties: false,
  required: ["enabled"],
  properties: {
    enabled: { type: "boolean" },
    trailMoney: { type: "number", exclusiveMinimum: 0 },
  },
} as const;
