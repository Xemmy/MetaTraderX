/**
 * SET_EA_CONFIG -- runtime override of the EA's Rescue Hedge tuning.
 *
 * MQL5 `input` variables are READ-ONLY at runtime, so this does not set an
 * input. The EA seeds a mutable global from each input in OnInit and reads
 * the global everywhere after that -- the same arrangement
 * `g_maxDrawdownPercent` already uses for the equity kill-switch ceiling
 * (BridgeEA.mq5). Overrides therefore last until the EA restarts or is
 * recompiled, at which point MT5's Inputs dialog takes over again. EA_CONFIG
 * reports `persisted: false` so the app states that as the EA's fact rather
 * than assuming it.
 *
 * Every field is optional: a partial update is the normal case, and an
 * omitted field is left exactly as it was. Every value is RE-CLAMPED EA-side
 * against a hard compile-time bound regardless of what passes here -- a
 * schema is advice to a well-behaved client, not a safety boundary. The EA
 * answers with an EA_CONFIG whose `notes` name any value it did not honour
 * verbatim.
 *
 * THE GOVERNING INVARIANT, enforced EA-side:
 *
 *   A live tuning change may only ever REFUSE a future action.
 *   It may never CLOSE or OPEN a position.
 *
 * That is what decides which fields reach a running rescue. `maxConcurrent`,
 * `maxHedgesCeiling` and a LOWERED `maxCyclesCeiling` only ever refuse a
 * future hedge, so they apply immediately. Everything else is snapshotted
 * into the rescue's slot at ARM time and applies only to rescues armed from
 * now on -- most importantly `maxLossMoney`, because tightening an abort
 * CLOSES BOTH LEGS, which must never be a side effect of editing a settings
 * field.
 *
 * WHAT IS ABSENT, AND WHY -- each omission is a safety property enforced by
 * the shape of the message rather than by validation logic, the same
 * technique that keeps `side`/`volume`/`sl` off RESCUE_HEDGE:
 *
 *   magicOffset        live hedge positions carry magics DERIVED from it.
 *                      Change it at runtime and every existing hedge leg
 *                      becomes unrecognisable to IsRescueMagic: the
 *                      OnTradeTransaction banking path stops recognising its
 *                      own fills, RescueCheckAdoptable misclassifies, and
 *                      IsEnvelopesMagic's upper bound moves. The result is
 *                      orphaned hedge legs that still carry stops and that
 *                      nothing will harvest or flatten. Never settable,
 *                      under any framing.
 *   adoptForeignMagic  the app has a bulk "Hedge All". Flipping this from a
 *                      phone widens that bulk action onto another EA's
 *                      positions. If it is ever exposed it needs its own
 *                      deliberate confirmation flow, not a settings switch.
 *   minSlSpreadMult    this IS the fail-fast guard added after a live
 *                      BTCUSDc rescue spent its entire submit budget
 *                      discovering INVALID_STOPS (10016) one broker
 *                      round-trip at a time. Lowering it re-opens that exact
 *                      failure.
 *   maxMarginFraction  G9. If free margin runs out mid-rescue the broker
 *                      stops out the LOSING leg first -- the host -- leaving
 *                      a naked hedge. The moment a trader most wants to
 *                      widen this is precisely the moment they must not.
 *   submit/close
 *   timeouts, retries  plumbing rather than economics. Reported by EA_CONFIG
 *                      so the app shows complete effective config; adding
 *                      setters later needs only new optional properties
 *                      here.
 *
 * The `rescue` nesting leaves room for a future `grid`/`envelopes` group
 * without minting a second message type.
 */
export const setEaConfigSchema = {
  $id: "SET_EA_CONFIG",
  type: "object",
  additionalProperties: false,
  // At least one of the two tuning groups must be present -- an update with
  // neither is a mistake, not a no-op read (EA_CONFIG is already broadcast on
  // connect). Unlike `rescue`, `killSwitch` is not unconditionally required:
  // a write can touch just the kill-switch group without saying anything
  // about rescue tuning, and vice versa.
  anyOf: [{ required: ["rescue"] }, { required: ["killSwitch"] }],
  properties: {
    /** Echoed back on the answering EA_CONFIG so the app can settle this specific write. */
    requestId: { type: "string", minLength: 1, maxLength: 64 },
    /**
     * Runtime override of the account-level equity kill-switch
     * (BridgeEA.mq5's CheckEquityKillSwitch). Both fields only ever change
     * what a FUTURE trip does -- the floor it compares equity against, and
     * whether it hedges or closes -- never an action in themselves, so both
     * apply live with no arm-time snapshot to reason about, unlike `rescue`.
     */
    killSwitch: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        /** Equity floor as percent of peak equity, clamped EA-side to [1, 25]. Default 20. */
        maxDrawdownPercent: { type: "number", minimum: 1, maximum: 25 },
        /**
         * Whether a trip freezes each owned position with an opposite-side
         * hedge instead of closing it outright. Requires a HEDGING-mode
         * account; on NETTING/EXCHANGE the EA closes regardless of this flag,
         * because an opposite order there reduces the position rather than
         * hedging it.
         */
        preferHedgeOnTrip: { type: "boolean" },
      },
    },
    rescue: {
      type: "object",
      additionalProperties: false,
      // An empty update is a mistake, not a no-op read: EA_CONFIG is already
      // broadcast on connect, so nothing needs to ask for it this way.
      minProperties: 1,
      properties: {
        /** Concurrent rescue slots. Only ever refuses a NEW arm; running slots are untouched. */
        maxConcurrent: { type: "integer", minimum: 1, maximum: 1000 },
        /** Hedge size as a fraction of the host's volume. Capped at 1 so a hedge never exceeds what it protects. */
        defaultHedgeRatio: { type: "number", exclusiveMinimum: 0, maximum: 1 },
        /**
         * LAST-RESORT stop distance only, in the symbol's quote currency. The
         * real default is derived from live ATR; when ATR isn't ready the EA
         * falls back to a percentage of price, and only reaches this flat
         * figure if price and spread are both unreadable. Labelling it as
         * "the" stop distance in a UI would be misleading.
         */
        defaultHedgeSlDistance: { type: "number", exclusiveMinimum: 0, maximum: 10000 },
        /** DEPRECATED alias for `defaultHedgeSlDistance`. See rescueHedge.schema.ts's `hedgeSlUsd`. */
        defaultHedgeSlUsd: { type: "number", exclusiveMinimum: 0, maximum: 10000 },
        /**
         * Account-currency profit at which a hedge leg is worth banking. A
         * FLOOR that arms the give-back ratchet, not a take-profit; 0 leaves
         * the Chandelier trail as the sole harvest timing.
         */
        defaultHarvest: { type: "number", minimum: 0, maximum: 1000000 },
        /** Percent of the hedge's peak profit that, once given back, banks it -- never below `defaultHarvest`. */
        defaultHarvestGiveBackPct: { type: "number", exclusiveMinimum: 0, maximum: 100 },
        /**
         * Whether newly armed rescues spend banked profit permanently
         * retiring host volume. Applies to rescues armed from now on, never
         * retroactively: switching it ON mid-rescue would make a settings
         * edit CLOSE part of a position, which the governing invariant above
         * forbids outright.
         */
        defaultDeleverage: { type: "boolean" },
        /** Percent of each banked harvest spent shaving the host; the rest is reserved as realized equity. */
        defaultDeleverageReinvestPct: { type: "number", minimum: 0, maximum: 95 },
        /** How far price must move back against the host before re-hedging, as a price distance. */
        rehedgeUsd: { type: "number", exclusiveMinimum: 0, maximum: 100000 },
        /**
         * Harvest-cycle ceiling. Maximum is 20 to match rescueHedge.schema.ts's
         * own `maxCycles` maximum -- a ceiling above what the ARM payload can
         * express would be a knob with no effect.
         */
        maxCyclesCeiling: { type: "integer", minimum: 1, maximum: 20 },
        /** Total hedges one rescue may open (a stopped-out hedge spends one of these but not a cycle). */
        maxHedgesCeiling: { type: "integer", minimum: 1, maximum: 50 },
        /** Combined-loss abort, 0 = disabled. Applies to rescues armed from now on -- never retroactively. */
        maxLossMoney: { type: "number", minimum: 0, maximum: 1000000 },
      },
    },
  },
} as const;
