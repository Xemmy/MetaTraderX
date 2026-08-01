/**
 * Multi-Symbol Price Streaming: "also stream live TICK/SYMBOL_INFO for these
 * symbols" (BridgeEA.mq5's HandleSubscribeSymbols). Forwarded to the EA
 * as-is -- each request is a full snapshot that replaces the EA's extra
 * watch-list wholesale, so the app can just resend it with an updated list
 * rather than tracking adds/removes itself.
 *
 * `symbols` uses the same 1-16 character bound as every other symbol field
 * here (executeOrder/deployStrategyX/getRegimeSnapshot) and is capped at 20
 * entries, matching BridgeEA.mq5's SYMBOL_WATCHLIST_MAX -- anything beyond
 * that the EA would silently drop anyway.
 */
export const subscribeSymbolsSchema = {
  $id: "SUBSCRIBE_SYMBOLS",
  type: "object",
  additionalProperties: false,
  required: ["symbols"],
  properties: {
    symbols: {
      type: "array",
      minItems: 1,
      maxItems: 20,
      items: { type: "string", minLength: 1, maxLength: 16 },
    },
  },
} as const;
