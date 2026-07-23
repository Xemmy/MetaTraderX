/** Cancels every pending order this EA owns (magic-number scoped). No fields. */
export const cancelPendingsSchema = {
  $id: "CANCEL_PENDINGS",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
