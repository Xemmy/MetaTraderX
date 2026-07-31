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
 *
 * `applyToAll` batches the modification across every one of this EA's
 * positions sharing `ticket`'s symbol (when `ticket` is given), or across
 * literally every position this EA owns (when neither `ticket` nor
 * `orderId` is given -- the pre-existing account-wide scope, now able to
 * use `mode: "price"` too instead of only pips).
 */
export const modifySlTpSchema = {
  $id: "MODIFY_SL_TP",
  type: "object",
  additionalProperties: false,
  not: {
    required: ["ticket", "orderId"],
  },
  anyOf: [{ required: ["sl"] }, { required: ["tp"] }, { required: ["slPips"] }, { required: ["tpPips"] }],
  properties: {
    ticket: { type: "integer", exclusiveMinimum: 0 },
    orderId: { type: "string", minLength: 1, maxLength: 64 },
    mode: { type: "string", enum: ["pips", "price"] },
    applyToAll: { type: "boolean" },
    sl: { type: "number", exclusiveMinimum: 0 },
    tp: { type: "number", minimum: 0 },
    slPips: { type: "number", exclusiveMinimum: 0 },
    tpPips: { type: "number", exclusiveMinimum: 0 },
  },
} as const;
