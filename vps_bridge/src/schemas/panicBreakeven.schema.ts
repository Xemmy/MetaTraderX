/**
 * One-shot: force-locks every one of this EA's positions that has already
 * reached its own fee-inclusive breakeven, right now -- the same sweep
 * GlobalBreakevenManager runs once armed and past its money threshold, but
 * triggered immediately instead. No fields.
 */
export const panicBreakevenSchema = {
  $id: "PANIC_BREAKEVEN",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
