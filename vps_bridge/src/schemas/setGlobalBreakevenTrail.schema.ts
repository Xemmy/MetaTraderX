/**
 * Extends the EA's GlobalBreakevenManager lock (SET_GLOBAL_BREAKEVEN) into a
 * fee-inclusive TRAILING stop. Has no effect on its own: it only ever moves a
 * leg's SL once that leg has already reached its own fee-inclusive breakeven
 * under the existing threshold-armed lock -- it extends that lock, never
 * bypasses or replaces it. `enabled` here is a SEPARATE, independently
 * toggleable switch from SET_GLOBAL_BREAKEVEN's own `enabled`, and -- like
 * that one -- is session-only (reset to InpGlobalBETrailEnabledDefault on EA
 * restart), not part of SET_EA_CONFIG's persisted snapshot.
 */
export const setGlobalBreakevenTrailSchema = {
  $id: "SET_GLOBAL_BREAKEVEN_TRAIL",
  type: "object",
  additionalProperties: false,
  required: ["enabled"],
  properties: {
    enabled: { type: "boolean" },
    /**
     * Minimum SL improvement, in pips, required before a trail update is
     * actually sent -- the throttle that keeps this from looking hyperactive
     * to the broker/LP: fewer, chunkier modifications instead of continuous
     * micro-adjustments. Optional: omitted leaves the EA's current value
     * (its Inputs-seeded default, or whatever a prior
     * SET_GLOBAL_BREAKEVEN_TRAIL last set) unchanged. 1000 is a usability
     * ceiling, not a safety one.
     */
    stepPips: { type: "number", exclusiveMinimum: 0, maximum: 1000 },
  },
} as const;
