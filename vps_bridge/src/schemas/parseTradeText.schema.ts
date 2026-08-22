/**
 * Text-to-Trades: "type one sentence, get a reviewable batch of grid
 * deploys." App->bridge only, answered directly by the bridge -- never
 * forwarded to the EA (relay.ts's forwardedToEa deliberately omits it),
 * same stance as Q_ASSISTANT. The bridge's reply is TRADE_INTENT
 * (symbols/sides/risk only, never a price/lot/stop -- see its own doc
 * comment in schemas/types.ts). See docs/TEXT_TO_TRADES_PLAN.md for the
 * full design, in particular why this produces DEPLOY_STRATEGY_X grid
 * deploys rather than EXECUTE_ORDER.
 *
 * `context.availableSymbols` is the broker's real symbol list, sent so the
 * model picks a symbol that actually exists on this account rather than
 * inventing one -- the deterministic `symbolMapper.ts` table stays the
 * authority either way; the model's guess is advisory only (see
 * TradeIntentPayload's `symbolGuess`).
 */
export const parseTradeTextSchema = {
  $id: "PARSE_TRADE_TEXT",
  type: "object",
  additionalProperties: false,
  required: ["text", "context"],
  properties: {
    // Bounded the same way Q_ASSISTANT's `question` is, generously above
    // anything a trader would type in one sentence but far short of
    // "cheap to spam" -- paired with this module's own rate-limit counter
    // (see wsServer.ts's checkTradeTextRateLimit).
    text: { type: "string", minLength: 1, maxLength: 1000 },
    context: {
      type: "object",
      additionalProperties: false,
      required: ["balance", "currency", "availableSymbols"],
      properties: {
        balance: { type: ["number", "null"] },
        currency: { type: ["string", "null"] },
        // Capped well above any real broker's tradable symbol count -- a
        // bound here is what keeps a pathological client payload from
        // ballooning prompt size/cost, not a reflection of any expected
        // catalog size.
        availableSymbols: {
          type: "array",
          maxItems: 200,
          items: { type: "string", minLength: 1, maxLength: 16 },
        },
      },
    },
  },
} as const;
