import { breakevenTrailCoverageSchema, breakevenTrailStepPipsSchema } from "./setGlobalBreakevenTrail.schema";
import { RESCUE_MAX_CYCLES } from "./rescueHedge.schema";

/**
 * SET_EA_CONFIG -- runtime override of the EA's Rescue Hedge tuning.
 *
 * MQL5 `input` variables are READ-ONLY at runtime, so this does not set an
 * input. The EA seeds a mutable global from each input in OnInit and reads
 * the global everywhere after that -- the same arrangement
 * `g_maxDrawdownPercent` already uses for the equity kill-switch ceiling
 * (BridgeEA.mq5). Overrides are persisted EA-side to a small JSON file per
 * (account, magic base) and restored automatically in OnInit, so they
 * survive an EA restart or recompile instead of reverting to MT5's Inputs
 * dialog. That can leave the Inputs dialog disagreeing with what is
 * actually running; the EA never lets that be silent -- it diffs the
 * restored values against the Inputs-clamped seed at startup and both logs
 * and raises an on-chart warning naming every field that disagrees.
 * EA_CONFIG reports `persisted: true` so the app states that as the EA's
 * fact rather than assuming it.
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
 * The `rescue` nesting leaves room for a future `envelopes` group without
 * minting a second message type -- `gridBreakeven` below was the first group
 * added that way, then `basketScope`, `globalBreakeven`, `manualRiskGuard`,
 * `manualTpGuard`, `reversalGuard`, `globalBreakevenTrail` and `virtualSlTp`.
 */
export const setEaConfigSchema = {
  $id: "SET_EA_CONFIG",
  type: "object",
  additionalProperties: false,
  // At least one tuning group must be present -- an update with none is a
  // mistake, not a no-op read (EA_CONFIG is already broadcast on connect).
  // No group is unconditionally required: a write can touch just the
  // kill-switch, just the grid breakeven, or just the rescue tuning without
  // saying anything about the others.
  anyOf: [
    { required: ["rescue"] },
    { required: ["killSwitch"] },
    { required: ["gridBreakeven"] },
    { required: ["basketScope"] },
    { required: ["globalBreakeven"] },
    { required: ["manualRiskGuard"] },
    { required: ["manualTpGuard"] },
    { required: ["reversalGuard"] },
    { required: ["globalBreakevenTrail"] },
    { required: ["virtualSlTp"] },
  ],
  properties: {
    /** Echoed back on the answering EA_CONFIG so the app can settle this specific write. */
    requestId: { type: "string", minLength: 1, maxLength: 64 },
    /**
     * Which positions a BASKET COMMAND may write to (BridgeEA.mq5's
     * IsCommandableMagic). Both false -- the default -- means only positions
     * this EA opened, which is how every basket command behaved before this
     * group existed.
     *
     * This is the setting that makes Global Basket Breakeven, PANIC_BREAKEVEN,
     * MODIFY_SL_TP's "every position" scope, CLOSE_ALL/NUKE_ALL, SCALE_OUT,
     * REVERSE_ALL and the standing basket rules act on trades the trader placed
     * by hand, and it also folds those trades' floating P&L into the basket
     * total those features arm on. It does NOT widen
     * BASKET_STATUS.totalFloatingPnl, so risk/drawdownGuard.ts keeps measuring
     * exactly what it measured before -- widening what that guard polices is a
     * separate risk-policy decision, not a side effect of widening control.
     *
     * WHAT STAYS OUT OF SCOPE regardless, each for its own reason:
     *
     *   equity kill-switch   fires autonomously on a drawdown trip. Flattening
     *                        hand-placed trades without anyone asking needs its
     *                        own deliberate decision, not this one.
     *   Chandelier trail,
     *   Grid Breakeven Lock  continuous writers keyed by our own magic bands.
     *                        Under this scope they would re-stop a hand-placed
     *                        trade every few seconds, forever.
     *   MODIFY_SL_TP by
     *   orderId              an orderId names a grid deploy or tranche group;
     *                        a hand-opened position has none to match.
     */
    basketScope: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        /** Let basket commands act on positions opened BY HAND in the terminal (magic 0). */
        includeManual: { type: "boolean" },
        /**
         * Additionally let them act on ANOTHER EA's positions.
         *
         * A separate switch because it is a different hazard, not a larger
         * version of the same one: the other EA keeps managing those tickets,
         * so both systems write stops to one position and the last writer wins.
         * The EA refuses this unless `includeManual` is also on, so the widest
         * scope can never be reached by flipping one switch, and the app puts a
         * typed confirmation in front of it -- the same treatment
         * `rescue.adoptForeignMagic` was held back for above.
         */
        includeForeign: { type: "boolean" },
      },
    },
    /**
     * Runtime override of the account-wide Global Basket Breakeven
     * (BridgeEA.mq5's GlobalBreakevenManager). SET_GLOBAL_BREAKEVEN already
     * toggles the feature on and off; this sets the money threshold it arms at,
     * which until now existed only as an EA input. That gap is most of why the
     * feature read as "does nothing": with no way to see or change the number
     * being waited for, a basket that never reached it looked identical to a
     * basket the feature was ignoring.
     *
     * Only ever decides WHEN a protective stop is tightened, so it can neither
     * open nor close a position and applies live with no arm-time snapshot.
     */
    globalBreakeven: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        /**
         * Total basket floating profit (P&L + swap + commission, across the
         * positions the current basketScope covers) at which every winning leg
         * is locked to its own fee-inclusive breakeven. Must be > 0: a
         * threshold of 0 would arm the sweep permanently, including on a basket
         * sitting at a loss, which is not what "once profit crosses X" means.
         */
        thresholdMoney: { type: "number", exclusiveMinimum: 0, maximum: 1000000 },
      },
    },
    /**
     * Trail Past Breakeven (BridgeEA.mq5's GlobalBreakevenManager trail): once
     * Global Basket Breakeven has locked a leg at its own fee-inclusive
     * breakeven, keep tightening that stop as price runs further. The same
     * switch, step and coverage SET_GLOBAL_BREAKEVEN_TRAIL carries -- that
     * command stays for the Dashboard's quick toggle -- plus `distancePips`,
     * which only this group sets. Both write the same EA state, and the EA
     * persists after either, so a restart never brings back a value the other
     * path has since replaced.
     *
     * Can only ever TIGHTEN a stop on a leg the breakeven lock already reached:
     * it never opens or closes a position, never loosens a stop, and does
     * nothing while Global Basket Breakeven itself is off (that switch stays on
     * SET_GLOBAL_BREAKEVEN and is not persisted). So every field applies live
     * from the next sweep.
     */
    globalBreakevenTrail: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        /** Master switch. False -- the default -- leaves locked legs parked at their breakeven stop. */
        enabled: { type: "boolean" },
        /**
         * Minimum SL improvement, in pips, before a trail update is sent -- the
         * throttle that keeps the trail from reading as hyperactive stop churn
         * to a broker/LP. Same bound as SET_GLOBAL_BREAKEVEN_TRAIL's
         * `stepPips`; re-clamped EA-side to [0.1, 1000]. 1000 is a usability
         * ceiling, not a safety one.
         */
        stepPips: breakevenTrailStepPipsSchema,
        /**
         * Extra room, in pips, between the current price and the trailed stop,
         * on top of the fee-inclusive offset (spread + commission + swap +
         * buffer). 0 -- the default -- is the original behaviour: the stop
         * hugs price. A larger value only DELAYS the next move, because a move
         * still has to beat the current stop by a full step, so raising it
         * never loosens a stop that already moved. 10000 is a usability
         * ceiling, not a safety one (pip size varies hugely across symbols).
         */
        distancePips: { type: "number", minimum: 0, maximum: 10000 },
        /** Which locked legs trail -- see setGlobalBreakevenTrail.schema.ts's `coverage`. */
        coverage: breakevenTrailCoverageSchema,
      },
    },
    /**
     * Manual Risk Guard (mt5_ea/ManualRiskGuard.mqh): the EA sets the stop
     * loss of positions opened BY HAND (magic 0) so each symbol + side group
     * risks at most `riskPercent` of balance. Every hand-opened position in a
     * group shares one SL, recomputed when lots are added or closed, so adding
     * 0.50 to a 0.01 tightens the stop on both.
     *
     * The one deliberate exception to this message's "a tuning change may
     * only REFUSE a future action" invariant: turning it on writes stops on
     * open positions straight away, and a group already losing more than its
     * budget gets an SL at the closest level the broker allows -- which will
     * likely stop it out. It is still SL-only: it never opens or closes a
     * position itself, and never touches a TP. The app puts a confirmation in
     * front of enabling it that says exactly this.
     *
     * A stop the trader tightens by hand is kept; one loosened past the budget
     * is pulled back. This EA's own positions, other EAs' positions and legs
     * adopted by a live rescue are never touched.
     */
    manualRiskGuard: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        /** Master switch. False -- the default -- leaves hand-opened positions exactly as the trader placed them. */
        enabled: { type: "boolean" },
        /**
         * Budget per symbol + side, percent of ACCOUNT_BALANCE. Re-clamped
         * EA-side to [0.01, 100]. Deliberately wide -- the trader chooses: a
         * tiny budget that lands inside the spread is reported OVER_BUDGET,
         * and 100 means one pair may lose the whole balance. The app asks for
         * an extra acknowledgement above 25.
         */
        riskPercent: { type: "number", minimum: 0.01, maximum: 100 },
        /**
         * Hold the stops THIS guard writes inside the EA (mt5_ea/VirtualSlTp.mqh)
         * instead of at the broker, even while `virtualSlTp.enabled` is off --
         * nothing on the MT5 chart or phone app. Switching it on also moves
         * the guard's existing broker stops into the EA at the same level.
         * `virtualSlTp.enabled` on overrides it (everything is virtual). Same
         * costs as `virtualSlTp`, and the same "only gates new levels" rule:
         * switching it off leaves stops already held virtual where they are.
         */
        virtual: { type: "boolean" },
      },
    },
    /**
     * Manual TP Guard (mt5_ea/ManualTpGuard.mqh): the take-profit counterpart
     * of `manualRiskGuard`. The EA sets the TP of positions opened BY HAND
     * (magic 0); every hand-opened position in a symbol + side group shares
     * one TP, measured from the group's volume-weighted average entry:
     *
     *   PIPS   TP = avg +/- pips * pip size
     *   MONEY  TP where the whole group's profit equals `money` (account
     *          currency, commission and swap excluded)
     *
     * Like `manualRiskGuard`, enabling it writes to open positions at once.
     * It is TP-only: it never opens or closes a position and never writes an
     * SL. A TP the trader set by hand is always kept -- the EA only fills an
     * empty TP and moves TPs it wrote itself. A group already past its target
     * gets no TP (reported BEYOND_PRICE) rather than one next to the price,
     * which would amount to closing it.
     *
     * `pips` and `money` are both kept EA-side; `mode` picks which one is in
     * force, so switching modes does not lose the other value.
     */
    manualTpGuard: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        /** Master switch. False -- the default -- leaves hand-opened TPs exactly as the trader placed them. */
        enabled: { type: "boolean" },
        mode: { type: "string", enum: ["PIPS", "MONEY"] },
        /**
         * Pip distance from the average entry. Re-clamped EA-side to
         * [0.1, 10000]: the ceiling is a usability bound, not a safety one --
         * a TP can only ever close a trade in profit.
         */
        pips: { type: "number", minimum: 0.1, maximum: 10000 },
        /** Group profit target in account currency. Re-clamped EA-side to [0.01, 1000000]. */
        money: { type: "number", minimum: 0.01, maximum: 1000000 },
        /**
         * Hold the take profits THIS guard writes inside the EA
         * (mt5_ea/VirtualSlTp.mqh) instead of at the broker, even while
         * `virtualSlTp.enabled` is off -- see `manualRiskGuard.virtual`; the
         * EA then closes the position itself at the TP.
         */
        virtual: { type: "boolean" },
      },
    },
    /**
     * Close on Reversal (mt5_ea/ReversalGuard.mqh): closes a whole symbol +
     * side group while it is STILL in profit once price starts to turn.
     * Covers every position the Basket Command Scope covers (minus rescue and
     * kill-switch hedge legs, which it never closes).
     *
     * Arms once the group's net profit (swap and estimated round-trip
     * commission included) reaches `armMoney`, then tracks the peak. An armed
     * group closes in full when it gives back `givebackPercent` of the peak
     * (checked at quote rate), or -- with `candleSignal` -- when a closed
     * `timeframe` bar breaks against it. It never closes below `lockMoney`
     * or at a loss: a gap through the floor is left to the trade's own stop.
     *
     * Only ever closes positions; never opens, modifies stops or touches
     * pending orders. Off by default. `lockMoney` must be below `armMoney`
     * -- the EA lowers it (with a note) when it isn't, since otherwise a group
     * would arm already below its floor.
     */
    reversalGuard: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        enabled: { type: "boolean" },
        /** Group net profit, account currency, that arms the guard. Re-clamped EA-side to [0.01, 1000000]. */
        armMoney: { type: "number", minimum: 0.01, maximum: 1000000 },
        /** Percent of the peak profit that may be given back before closing. Re-clamped EA-side to [5, 95]. */
        givebackPercent: { type: "number", minimum: 5, maximum: 95 },
        /** Minimum net profit kept; below it the guard stands aside. 0 = just "not a loss". */
        lockMoney: { type: "number", minimum: 0, maximum: 1000000 },
        /** Also close when a closed bar breaks against the group (BUY: close below the previous low). */
        candleSignal: { type: "boolean" },
        /** Bar size for that signal -- small on purpose, so the exit reacts close to the turn. */
        timeframe: { type: "string", enum: ["M1", "M5", "M15"] },
        /** Ignore reversal bars whose body is smaller than this many points; 0 = any. */
        minBodyPoints: { type: "number", minimum: 0, maximum: 100000 },
      },
    },
    /**
     * Virtual SL/TP (mt5_ea/VirtualSlTp.mqh): the stop loss and take profit of
     * positions opened BY HAND (magic 0) and of app-placed EXECUTE_ORDER legs
     * are held inside the EA rather than sent to the broker. Nothing shows on
     * the MT5 chart, trail / breakeven / guard moves stop generating trade-
     * server modify requests, and the EA closes the position itself the moment
     * price reaches a level. Grid, Z-VWAP, Profit Cycle, Rescue and kill-switch
     * hedge legs are out of scope and keep their broker-side stops.
     *
     * `enabled` only governs whether NEW virtual levels are created. A level
     * already held keeps being enforced after it is switched off, so turning
     * it off can never strip protection from a trade that is open; it does not
     * move existing virtual levels back to the broker either.
     *
     * Costs the app must say out loud when enabling: with no broker-side stop
     * a position is unprotected while the MT5 terminal or VPS is down, and a
     * virtual stop fills at market, so a gap can cost more than a resting
     * broker stop would. Positions that already carry a broker SL/TP are left
     * exactly as they are until a level on them is edited.
     */
    virtualSlTp: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        /** Master switch for creating virtual levels. False -- the default -- keeps SL/TP broker-side. */
        enabled: { type: "boolean" },
      },
    },
    /**
     * Runtime override of the Grid Breakeven Lock (StrategyXGrid.mqh's
     * GridBreakevenUpdate): moves a STRATEGY X GRID leg's stop to that leg's
     * own fee-inclusive breakeven once the leg itself is far enough into
     * profit.
     *
     * Deliberately scoped to grid legs. The pre-existing account-wide
     * GlobalBreakevenManager (SET_GLOBAL_BREAKEVEN) arms off total basket
     * profit and then sweeps every magic band with no per-strategy branch, so
     * a grid leg could be moved to breakeven by profit earned somewhere else
     * entirely. While `enabled` is true that sweep skips grid legs, leaving
     * exactly one automatic breakeven writer on them.
     *
     * All three only ever decide whether a FUTURE sweep fires; none opens or
     * closes anything, and the sweep never loosens a stop that is already
     * tighter (a Chandelier-trailed leg keeps the trail's stop), so all three
     * apply live with no arm-time snapshot to reason about.
     */
    gridBreakeven: {
      type: "object",
      additionalProperties: false,
      minProperties: 1,
      properties: {
        /** Master switch. False -- the default -- leaves grid legs to the outer SL and whatever trail is armed. */
        enabled: { type: "boolean" },
        /**
         * Profit in POINTS, measured on the leg itself, at which that leg is
         * moved to its own breakeven. 0 disables this trigger. Evaluated
         * against `triggerMoney` as whichever-comes-first, so enabling with
         * both at 0 arms nothing -- the EA says so in its EA_CONFIG notes
         * rather than silently protecting nothing.
         */
        triggerPoints: { type: "number", minimum: 0, maximum: 1000000 },
        /**
         * The same trigger in account currency, counting P&L + swap +
         * commission (the formula every "profit" figure in the EA uses).
         * 0 disables this trigger.
         */
        triggerMoney: { type: "number", minimum: 0, maximum: 1000000 },
      },
    },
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
        /**
         * Equity floor as percent of peak equity, clamped EA-side to
         * 0 or [1, 99]. Default 80. 0 disables the kill-switch entirely --
         * an explicit affordance, not a slider value, since 0 is not part
         * of the continuous [1, 99] range.
         */
        maxDrawdownPercent: { type: "number", minimum: 0, maximum: 99 },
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
        maxCyclesCeiling: { type: "integer", minimum: 1, maximum: RESCUE_MAX_CYCLES },
        /** Total hedges one rescue may open (a stopped-out hedge spends one of these but not a cycle). */
        maxHedgesCeiling: { type: "integer", minimum: 1, maximum: 50 },
        /** Combined-loss abort, 0 = disabled. Applies to rescues armed from now on -- never retroactively. */
        maxLossMoney: { type: "number", minimum: 0, maximum: 1000000 },
      },
    },
  },
} as const;
