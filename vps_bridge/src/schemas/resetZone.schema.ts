/**
 * Manually clears the EA's Zone Exhaustion Guard state for one Strategy X
 * grid (see ResetZonePayload in ./types.ts). orderId -- the grid's
 * deployId -- is required; whether that deployId names a live grid, and
 * whether the given level (if any) actually exists on it, are EA-side
 * checks -- this schema only enforces the envelope shape.
 */
export const resetZoneSchema = {
  $id: "RESET_ZONE",
  type: "object",
  additionalProperties: false,
  required: ["orderId"],
  properties: {
    orderId: { type: "string", minLength: 1, maxLength: 64 },
    level: { type: "integer", minimum: 0 },
  },
} as const;
