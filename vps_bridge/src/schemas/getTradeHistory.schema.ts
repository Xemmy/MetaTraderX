/** Most entries one GET_TRADE_HISTORY may ask for. */
export const TRADE_HISTORY_MAX_LIMIT = 1000;

/**
 * Trade journal request: "what has this account's journal recorded?"
 * (persistence/tradeJournal.ts). Answered by the bridge itself from that
 * account's own journal file -- never forwarded to the EA (relay.ts's
 * forwardedToEa omits it), same "bridge-native read" shape as
 * GET_AVAILABLE_SYMBOLS/GET_NEWS.
 *
 * All three fields are optional filters, not a required shape -- an empty
 * envelope is a valid "give me the most recent entries" request.
 * `limit`'s upper bound is also TradeJournal.read's own hard cap
 * (persistence/tradeJournal.ts's MAX_LIMIT reads this constant) so a request for more than the
 * journal will ever return fails validation rather than silently clamping.
 */
export const getTradeHistorySchema = {
  $id: "GET_TRADE_HISTORY",
  type: "object",
  additionalProperties: false,
  properties: {
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    since: { type: "number", minimum: 0 },
    limit: { type: "integer", minimum: 1, maximum: TRADE_HISTORY_MAX_LIMIT },
  },
} as const;
