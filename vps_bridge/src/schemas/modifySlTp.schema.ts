/**
 * Granular TP/SL modification (see ModifySlTpPayload in ./types.ts for the
 * three scopes). This schema only enforces the envelope shape and the
 * ticket/orderId mutual exclusivity -- which pair of fields is actually
 * meaningful for a given scope (absolute sl/tp vs relative slPips/tpPips)
 * is validated by the EA itself, same as other cross-field rules in this
 * protocol (e.g. SET_BASKET_TARGET's targetMoney requirement).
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
    sl: { type: "number", exclusiveMinimum: 0 },
    tp: { type: "number", minimum: 0 },
    slPips: { type: "number", exclusiveMinimum: 0 },
    tpPips: { type: "number", exclusiveMinimum: 0 },
  },
} as const;
