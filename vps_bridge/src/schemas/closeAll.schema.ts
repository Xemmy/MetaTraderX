/** Force-closes every open position this EA owns (magic-number scoped). No fields. */
export const closeAllSchema = {
  $id: "CLOSE_ALL",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
