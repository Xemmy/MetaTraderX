/**
 * START_PROFIT_CYCLE: begin amortizing one losing position with scalp
 * profits (mt5_ea/ProfitCycle.mqh).
 *
 * A cycle runs a mean-reversion scalp ladder alongside the target and
 * spends `reinvestmentRatio` of each banked scalp partially closing it.
 * Closing that slice realizes its share of the floating loss, funded by
 * the scalp rather than by the account.
 *
 * Every field except `targetTicket` is optional -- the EA has a default
 * for each, and every one is RE-CLAMPED EA-side against `const` bounds
 * regardless of what this schema allowed. That is deliberate and mirrors
 * HandleRescueHedge's stance: a schema is advice to a well-behaved
 * client, not a safety boundary.
 *
 * Note what is ABSENT and why:
 *   - no `side` and no scalp direction. The ladder is direction-neutral
 *     by construction, which is what stops it deepening the very
 *     position it is paying down. A wire field could not express a
 *     directional preference without breaking that.
 *   - no `adxMax`. The trend filter is the entire defence against
 *     range-scalping a trend, so its ceiling stays a `const` in the EA
 *     where no wire message can widen it -- the same reasoning that
 *     keeps `minSlSpreadMult` off SET_EA_CONFIG.
 *   - no way to close the target outright. Shaving is the only thing
 *     that ever touches it; STOP_PROFIT_CYCLE closes scalps and leaves
 *     the position at whatever size the shaves brought it to.
 */
export const startProfitCycleSchema = {
  $id: "START_PROFIT_CYCLE",
  type: "object",
  additionalProperties: false,
  required: ["targetTicket"],
  properties: {
    /**
     * The losing position to shave, as a decimal string.
     *
     * A string rather than a number because MT5 tickets are 64-bit and
     * JSON has no integer type -- a large ticket silently loses precision
     * as an IEEE double, and shaving the wrong position is not a failure
     * mode worth risking for tidiness. (reducePosition.schema.ts still
     * takes a numeric ticket; that inconsistency is real and noted in the
     * README rather than changed underneath a shipped command.)
     */
    targetTicket: { type: "string", pattern: "^[0-9]+$", minLength: 1, maxLength: 20 },
    /** Client-generated id, echoed on PROFIT_CYCLE_STATUS and PROFIT_CYCLE_REJECTED. */
    cycleId: { type: "string", minLength: 1, maxLength: 64 },
    /** Informational: the EA reads the symbol off the position itself. */
    symbol: { type: "string", minLength: 1, maxLength: 32 },

    // --- Optional tuning, all snapshotted at START and re-clamped EA-side ---

    /**
     * Fraction of each scalp's realized profit spent shaving. Capped
     * below 1.0 so some buffer always survives: a cycle that reinvested
     * everything would have nothing behind it in a losing streak.
     */
    reinvestmentRatio: { type: "number", minimum: 0.1, maximum: 0.95 },
    /** Scalp ladder spacing as a multiple of ATR(M5,14). */
    atrGridMult: { type: "number", minimum: 0.5, maximum: 10 },
    /** Lots per scalp leg. */
    scalpVolume: { type: "number", exclusiveMinimum: 0, maximum: 5 },
    /**
     * Stop the cycle once cumulative scalp P&L (wins, losses, costs)
     * falls below -this. 0 disables it, and then the trader is the only
     * stop -- the app has to say so rather than leaving it implied.
     */
    maxScalpLossMoney: { type: "number", minimum: 0, maximum: 1000000 },
    /** Scalp take-profit as a multiple of the grid step. */
    tpAtrMult: { type: "integer", minimum: 1, maximum: 10 },
  },
} as const;
