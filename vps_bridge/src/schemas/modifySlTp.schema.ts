/**
 * Granular TP/SL modification (see ModifySlTpPayload in ./types.ts for the
 * three scopes). This schema only enforces the envelope shape and the
 * ticket/orderId mutual exclusivity -- which pair of fields is actually
 * meaningful for a given scope (absolute sl/tp vs relative slPips/tpPips),
 * how `mode`/`applyToAll` combine with a scope, and `sl`/`tp`'s meaning
 * under `mode: "pips"` (a pips distance, not a price) are all validated by
 * the EA itself, same as other cross-field rules in this protocol (e.g.
 * SET_BASKET_TARGET's targetMoney requirement).
 *
 * `mode` picks how `sl`/`tp` are interpreted:
 *   - "price" (default when omitted and sl/tp are given): sl/tp are
 *     absolute prices, rounded via NormalizeDouble(price, _Digits).
 *   - "pips": sl/tp are a pips distance from each targeted position's OWN
 *     entry price, applied on the correct side for that position's
 *     direction (mirrors the legacy slPips/tpPips fields, which remain
 *     supported for backward compatibility and take priority over sl/tp
 *     when both are present under "pips" mode).
 *   - "money": slMoney/tpMoney are the amount each targeted position loses at
 *     its SL / makes at its TP, at its OWN lots (the EA does the conversion).
 *
 * `moneyBasis` picks what a money amount is measured against:
 *   - "perPosition" (default when omitted -- what money mode always meant):
 *     each position gets its own price from its own entry and lots.
 *   - "combined": ONE shared price for the whole batch, placed from the
 *     volume-weighted average entry so every position together loses /
 *     makes the amount (distance = money / (total lots * tickValue /
 *     tickSize)). Only meaningful with money mode + `ticket` + `applyToAll`
 *     + `direction` -- one level can't be valid for both sides of a hedge --
 *     and the EA refuses any other pairing rather than guess. Without it,
 *     a "$500 max loss" on a 32-position pair put 32 different stops on and
 *     risked 32 x $500.
 *
 * `slMoneySide` ("loss" default | "profit") says whether `slMoney` is the
 * amount lost at the stop or the profit it locks in. "profit" is only
 * satisfiable once the position/side already shows more than that profit; the
 * EA/broker refuses a stop on the wrong side of the market. An EA build that
 * predates the field ignores it and would place a loss stop, so the app should
 * only send "profit" to an EA that supports it.
 *
 * `applyToAll` batches the modification across every one of this EA's
 * positions sharing `ticket`'s symbol (when `ticket` is given), or across
 * literally every position this EA owns (when neither `ticket` nor
 * `orderId` is given -- the pre-existing account-wide scope, now able to
 * use `mode: "price"` too instead of only pips).
 *
 * `direction` narrows an `applyToAll` batch to one SIDE of the symbol. On a
 * hedging account a pair can hold buys and sells at once, and they need
 * opposite stops -- one absolute price cannot be a valid stop for both, since
 * a level below the market protects a long and is already breached for a
 * short. Without this, "set a stop on my XAUUSD" could only mean every
 * position on the symbol, which is wrong whenever both sides are open.
 *
 * Omitted means what it always meant: both sides. Additive and backward
 * compatible -- an EA build that ignores the field behaves exactly as before,
 * which is why it narrows rather than being required.
 */
export const modifySlTpSchema = {
  $id: "MODIFY_SL_TP",
  type: "object",
  additionalProperties: false,
  not: {
    required: ["ticket", "orderId"],
  },
  anyOf: [{ required: ["sl"] }, { required: ["tp"] }, { required: ["slPips"] }, { required: ["tpPips"] },
    { required: ["slMoney"] },
    { required: ["tpMoney"] },
  ],
  properties: {
    ticket: { type: "integer", exclusiveMinimum: 0 },
    orderId: { type: "string", minLength: 1, maxLength: 64 },
    mode: { type: "string", enum: ["pips", "price", "money"] },
    applyToAll: { type: "boolean" },
    /** Narrows an `applyToAll` batch to one side. Omitted = both sides. */
    direction: { type: "string", enum: ["BUY", "SELL"] },
    sl: { type: "number", exclusiveMinimum: 0 },
    tp: { type: "number", minimum: 0 },
    slPips: { type: "number", exclusiveMinimum: 0 },
    tpPips: { type: "number", exclusiveMinimum: 0 },
    /**
     * Money mode: the amount (account currency) EACH targeted position loses
     * at its SL / makes at its TP, at its own lots. The EA converts it to a
     * price distance from the position's entry.
     */
    slMoney: { type: "number", exclusiveMinimum: 0 },
    tpMoney: { type: "number", exclusiveMinimum: 0 },
    /** What slMoney/tpMoney are measured against -- see the header. Omitted = perPosition. */
    moneyBasis: { type: "string", enum: ["perPosition", "combined"] },
    /**
     * Which side of the entry `slMoney` puts the stop on. "loss" (default when
     * omitted) = the amount lost at the SL; "profit" = the amount still made at
     * the SL, i.e. a stop that locks that profit in. `slMoney` stays a positive
     * magnitude either way.
     */
    slMoneySide: { type: "string", enum: ["loss", "profit"] },
  },
} as const;
