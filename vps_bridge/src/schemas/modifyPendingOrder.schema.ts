/**
 * Edits ONE resting pending order by ticket (Android -> EA): any of its entry
 * price, stop loss, take profit and expiry. At least one must be given.
 *
 *   price   new entry (ORDER_PRICE_OPEN). Absolute price.
 *   sl/tp   absolute prices; 0 REMOVES that stop -- MT5's own "unset"
 *           convention, same as PendingOrderPayload's sl/tp.
 *   expiresInMinutes  minutes from now; 0 makes the order good-till-cancelled.
 *           Relative on purpose: MT5 expirations are in the BROKER's server
 *           time, which the phone doesn't know, so an absolute epoch built
 *           on the phone would land hours off. The EA adds this to
 *           TimeTradeServer(). Capped at one year.
 *
 * MT5's TRADE_ACTION_MODIFY is not a partial update, so the EA reads every
 * field from the live order and replaces only the ones named here -- an
 * omitted field is left exactly as it is, never wiped.
 *
 * Side and distance rules (entry vs the market, SL/TP vs the new entry, the
 * broker's stops/freeze levels, whether the symbol allows the expiry mode)
 * are enforced by the EA, which has the live quote; this schema only checks
 * shape. Strategy X grid legs accept sl/tp only -- their entry and expiry
 * belong to the grid (see cancelPendingOrder.schema.ts).
 */
export const modifyPendingOrderSchema = {
  $id: "MODIFY_PENDING_ORDER",
  type: "object",
  additionalProperties: false,
  required: ["ticket"],
  anyOf: [{ required: ["price"] }, { required: ["sl"] }, { required: ["tp"] }, { required: ["expiresInMinutes"] }],
  properties: {
    ticket: { type: "integer", exclusiveMinimum: 0 },
    price: { type: "number", exclusiveMinimum: 0 },
    sl: { type: "number", minimum: 0 },
    tp: { type: "number", minimum: 0 },
    expiresInMinutes: { type: "integer", minimum: 0, maximum: 525600 },
  },
} as const;
