/** Outer envelope wrapping every signed WSS message. */
export const envelopeSchema = {
  $id: "ENVELOPE",
  type: "object",
  additionalProperties: false,
  required: ["type", "timestamp", "nonce", "signature", "payload"],
  properties: {
    type: {
      type: "string",
      enum: [
        "ACCOUNT_INFO",
        "EXECUTE_ORDER",
        "TRADE_UPDATE",
        "CLOSE_POSITION",
        "SET_GLOBAL_BREAKEVEN",
        "DEPLOY_STRATEGY_X",
      ],
    },
    timestamp: { type: "integer" },
    nonce: { type: "string", minLength: 8, maxLength: 128 },
    signature: { type: "string", minLength: 32, maxLength: 128, pattern: "^[0-9a-fA-F]+$" },
    payload: { type: "object" },
  },
} as const;
