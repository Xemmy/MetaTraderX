/** `stepPips` bound, shared with SET_EA_CONFIG's `globalBreakevenTrail.stepPips`. */
export const breakevenTrailStepPipsSchema = { type: "number", exclusiveMinimum: 0, maximum: 1000 } as const;

/** `coverage` enum, shared with SET_EA_CONFIG's `globalBreakevenTrail.coverage`. */
export const breakevenTrailCoverageSchema = { type: "string", enum: ["ALL", "HALF"] } as const;

/**
 * Extends the EA's GlobalBreakevenManager lock (SET_GLOBAL_BREAKEVEN) into a
 * fee-inclusive TRAILING stop. Has no effect on its own: it only ever moves a
 * leg's SL once that leg has already reached its own fee-inclusive breakeven
 * under the existing threshold-armed lock -- it extends that lock, never
 * bypasses or replaces it. `enabled` here is a SEPARATE, independently
 * toggleable switch from SET_GLOBAL_BREAKEVEN's own `enabled`.
 *
 * This is the Dashboard's quick toggle. The same state is also settable
 * through SET_EA_CONFIG's `globalBreakevenTrail` group (Settings -> EA
 * Tuning), which additionally carries `distancePips` -- deliberately not
 * added here, so this command's shape is unchanged for older app builds.
 * From EA 3.90 the trail is no longer session-only: the EA persists its
 * state into the EA_CONFIG snapshot after this command as well and answers
 * with an EA_CONFIG, so a restart restores what the trader last set from
 * either screen. An older EA still resets it to the Inputs on restart.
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
    stepPips: breakevenTrailStepPipsSchema,
    /**
     * Which locked legs the trail applies to. "ALL" trails every leg the
     * breakeven lock has reached (the original behaviour). "HALF" trails only
     * the OLDEST ceil(n/2) locked legs of each symbol+direction group; the
     * newer ones stay parked at their fee-inclusive breakeven with room to
     * run. Oldest-first (not most-profitable-first) so membership is stable
     * across sweeps instead of legs flipping in and out as prices move.
     * Optional: omitted leaves the EA's current coverage unchanged, same as
     * stepPips. A closed enum, not a percentage -- the EA only implements
     * these two rules.
     */
    coverage: breakevenTrailCoverageSchema,
  },
} as const;
