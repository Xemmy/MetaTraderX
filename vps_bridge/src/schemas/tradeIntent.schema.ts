/**
 * Shape of the JSON the model must return for a PARSE_TRADE_TEXT parse.
 * Deliberately NOT registered in validator.ts's payloadValidators/
 * MessageType record -- TRADE_INTENT is a bridge->app reply (like
 * AssistantResponsePayload), never an app-originated envelope payload.
 * `tradeText/intentParser.ts` compiles and uses this schema directly to
 * ajv-validate the model's own output before it is ever sent to the app.
 *
 * This is the enforcement point for "the model extracts intent only": no
 * price, lot size, or stop field exists anywhere in this schema, so
 * `additionalProperties: false` means the model cannot smuggle one through
 * even if the prompt is defeated by adversarial input
 * (docs/TEXT_TO_TRADES_PLAN.md's "safety invariants").
 */
export const tradeIntentSchema = {
  $id: "TRADE_INTENT_MODEL_OUTPUT",
  type: "object",
  additionalProperties: false,
  required: ["trades", "risk", "riskScope"],
  properties: {
    // Capped well below the EA's REGIME_WATCHLIST_MAX (20) -- see
    // TEXT_TO_TRADES_PLAN.md's "await ATR" step, which subscribes one
    // symbol per trade and must stay under that ceiling with headroom for
    // symbols the trader is already watching elsewhere in the app.
    trades: {
      type: "array",
      minItems: 1,
      maxItems: 10,
      items: {
        type: "object",
        additionalProperties: false,
        required: ["symbolText", "symbolGuess", "side"],
        properties: {
          symbolText: { type: "string", minLength: 1, maxLength: 64 },
          symbolGuess: { type: "string", minLength: 1, maxLength: 16 },
          side: { type: "string", enum: ["BUY", "SELL"] },
        },
      },
    },
    risk: {
      type: "object",
      additionalProperties: false,
      required: ["kind", "value"],
      properties: {
        kind: { type: "string", enum: ["percent", "money"] },
        value: { type: "number", exclusiveMinimum: 0 },
      },
    },
    riskScope: { type: "string", enum: ["perTrade", "total"] },
    currency: { type: "string", minLength: 1, maxLength: 8 },
    unresolved: {
      type: "array",
      maxItems: 20,
      items: { type: "string", minLength: 1, maxLength: 200 },
    },
    notes: { type: "string", maxLength: 500 },
  },
} as const;
