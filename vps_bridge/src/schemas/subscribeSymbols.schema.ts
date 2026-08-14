/**
 * Multi-Symbol Price Streaming: "also stream live TICK/SYMBOL_INFO for these
 * symbols" (BridgeEA.mq5's HandleSubscribeSymbols). Forwarded to the EA
 * as-is -- each request is a full snapshot that replaces the EA's extra
 * watch-list wholesale, so the app can just resend it with an updated list
 * rather than tracking adds/removes itself.
 *
 * `symbols` uses the same 1-16 character bound as every other symbol field
 * here (executeOrder/deployStrategyX/getRegimeSnapshot) and is capped at 32
 * entries, matching BridgeEA.mq5's SYMBOL_WATCHLIST_MAX -- anything beyond
 * that the EA would silently drop anyway.
 *
 * This cap is a HARD REJECTION, not a trim: one symbol over and the whole
 * envelope fails validation (wsServer.ts's validatePayloadForType arm), so
 * the EA's entire watch list is left as it was and every symbol the app
 * wanted goes unstreamed -- not just the overflow. The app therefore
 * truncates to the same number client-side
 * (DashboardNotifier.maxWatchedSymbols), making this the backstop rather
 * than the primary guard. All three constants must move together.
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
      maxItems: 32,
      items: { type: "string", minLength: 1, maxLength: 16 },
    },
  },
} as const;
