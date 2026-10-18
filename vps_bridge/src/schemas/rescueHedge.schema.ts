/** Upper bound on `maxCycles`; SET_EA_CONFIG's `rescue.maxCyclesCeiling` shares it. */
export const RESCUE_MAX_CYCLES = 20;

/**
 * Rescue Hedge: freeze a losing position by opening an opposite-side hedge
 * against it, then work that hedge to bank realized profit against the
 * frozen loss until the pair nets back to a target.
 *
 * WHAT THIS ACTUALLY DOES, because the name invites the wrong reading: a
 * hedge does not reduce a loss. The instant it fills, combined P&L is
 * FROZEN roughly where it already was, minus the entry spread, minus the
 * second leg's commission, minus both legs' swap for as long as they stay
 * open. On XAUUSD both legs typically carry negative swap. The number gets
 * strictly worse at the moment of hedging and only improves if the harvest
 * cycles bank more than the costs -- which needs the market to oscillate.
 * In a one-way trend it cannot work. The app's confirm sheet must show the
 * current loss beside the target rather than promising a recovery.
 *
 * Modes:
 *   ARM            adopt `ticket` and open the first hedge
 *   RELEASE        stop managing, leave both positions untouched (this
 *                  leaves a hedge open with nothing watching it)
 *   FLATTEN_HEDGE  close the hedge, restoring the pre-rescue state
 *   FLATTEN_BOTH   close both sides now
 *
 * "Cancel" is deliberately not a mode: those three endings differ enough
 * that guessing between them would be guessing with the trader's money.
 *
 * Note what is ABSENT, and why -- each omission is a safety property the
 * schema enforces by construction rather than by validation:
 *
 *   no `side`    the hedge side is DERIVED from the host's, so there is no
 *                representable request that adds to the losing side. The EA
 *                can never average down because no wire message can ask it
 *                to.
 *   no `volume`  derived from the host's live remaining volume and capped
 *                at it, so the pair is at worst flat and never net-reversed.
 *                `hedgeRatio`'s `maximum: 1` mirrors that cap here.
 *   no absolute SL price
 *                only a price DISTANCE (in the symbol's own quote currency),
 *                which cannot land on the wrong side of an entry the client
 *                cannot see. Every hedge leg carries a stop; there is no way
 *                to ask for one without.
 *
 * Every numeric field is re-clamped EA-side against a hard input ceiling
 * regardless of what passes here -- a schema is advice to a well-behaved
 * client, not a safety boundary.
 *
 * Requires a HEDGING account. On NETTING/EXCHANGE an opposite-side order
 * reduces the position rather than opening a hedge, so the EA refuses with
 * RESCUE_REJECTED and the app hides the control (see ACCOUNT_INFO's
 * `marginMode`/`hedgingSupported`). REDUCE_POSITION is the honest
 * equivalent there.
 */
export const rescueHedgeSchema = {
  $id: "RESCUE_HEDGE",
  type: "object",
  additionalProperties: false,
  required: ["mode", "ticket"],
  properties: {
    mode: { type: "string", enum: ["ARM", "RELEASE", "FLATTEN_HEDGE", "FLATTEN_BOTH"] },
    ticket: { type: "integer", minimum: 1 },
    rescueId: { type: "string", minLength: 1, maxLength: 64 },

    // --- ARM-only tuning, all optional (the EA has a default for each) ---

    /** Hedge size as a fraction of the host's volume. Capped at 1.0 so the hedge can never exceed the position it protects. */
    hedgeRatio: { type: "number", exclusiveMinimum: 0, maximum: 1 },
    /**
     * Stop distance for each hedge leg, as a price distance in the symbol's
     * own quote currency (e.g. USD for XAUUSD) -- a distance, never a price.
     * Was pip-denominated until that was found to run through an FX pip-size
     * convention: on a 3-digit XAUUSD quote, "150 pips" silently meant $1.50,
     * inside normal noise and rejected by the broker as INVALID_STOPS.
     */
    hedgeSlDistance: { type: "number", exclusiveMinimum: 0, maximum: 10000 },
    /**
     * DEPRECATED alias for `hedgeSlDistance`, kept for one release.
     *
     * The old name read like money at risk and is not: it is a price
     * distance, which is why $15 was sane on gold and inside the spread on
     * BTC. Renaming it in one step would mean a version-skewed bridge and EA
     * silently dropping the field -- and a rescue arming on a stop nobody
     * chose is worse than a bad name. The EA prefers `hedgeSlDistance` and
     * falls back to this.
     */
    hedgeSlUsd: { type: "number", exclusiveMinimum: 0, maximum: 10000 },
    /**
     * Account-currency profit at which a hedge leg is worth banking.
     *
     * This is a FLOOR, not a take-profit: reaching it arms the give-back
     * ratchet below rather than closing the hedge, so a hedge that keeps
     * running keeps running. Omit (or 0) to disable the ratchet entirely and
     * leave the Chandelier trail as the sole harvest timing, which is what
     * this field did before it was wired up.
     */
    harvestMoney: { type: "number", exclusiveMinimum: 0 },
    /**
     * Percent of the hedge's PEAK floating profit that, once given back,
     * banks the hedge -- provided the leg is still at or above
     * `harvestMoney`. That floor is the point: without it a hedge that
     * peaked at 80 banks at 52 on a 35% give-back even when the trader asked
     * to bank no less than 25.
     *
     * The Chandelier trail stays armed underneath and remains the outer
     * stop, so a one-way move still runs; this is the inner stop that keeps
     * a good cycle from evaporating. Ignored when `harvestMoney` is absent.
     */
    harvestGiveBackPct: { type: "number", exclusiveMinimum: 0, maximum: 100 },
    /**
     * Spend banked harvest profit permanently retiring part of the HOST,
     * rather than only accumulating it against a frozen loss.
     *
     * This REALIZES a proportional slice of the loss -- it is the one thing
     * in this feature that makes the position smaller instead of merely
     * frozen, and the app must say so plainly rather than presenting it as
     * free progress. Off unless asked for. Shaving only ever happens while
     * no hedge is live, so the pair can never be left net-reversed by it.
     */
    deleverage: { type: "boolean" },
    /**
     * Percent of each banked harvest spent on the shave above; the remainder
     * is reserved as realized equity. Capped below 100 for the same reason
     * ProfitCycle caps its own reinvestment ratio at 0.95: a cycle that
     * spends everything it earns never banks anything.
     */
    deleverageReinvestPct: { type: "number", minimum: 0, maximum: 95 },
    /**
     * Combined net (banked + both legs floating) at which both sides close.
     * 0 = flat. Deliberately unbounded below: "get me out at -50 instead of
     * -200" is the honest and most achievable ask, and refusing to express
     * it would push traders toward targets they cannot reach.
     */
    netTargetMoney: { type: "number" },
    /** Hard cap on harvest cycles. Re-clamped EA-side. */
    maxCycles: { type: "integer", minimum: 1, maximum: RESCUE_MAX_CYCLES },
    /**
     * Combined-loss abort in account currency. Omit or 0 for no automatic
     * abort, in which case the trader is the only stop -- the app must say
     * so plainly rather than leaving it implied.
     */
    abortLossMoney: { type: "number", minimum: 0 },
  },
} as const;
