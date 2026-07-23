/**
 * One-shot: partially closes `percent` of every one of this EA's open
 * positions' volume immediately. A level whose scaled volume would round
 * below the broker's volume minimum is skipped by the EA; a level that
 * rounds up to (or past) 100% is closed in full instead of left as a no-op
 * partial.
 */
export const scaleOutSchema = {
  $id: "SCALE_OUT",
  type: "object",
  additionalProperties: false,
  required: ["percent"],
  properties: {
    percent: { type: "number", exclusiveMinimum: 0, maximum: 100 },
  },
} as const;
