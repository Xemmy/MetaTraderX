/**
 * News feed request (docs/NEWS_FEED_PLAN.md): "what's on the economic
 * calendar and in the headlines right now?". No fields -- news is identical
 * for every account, unlike GET_REGIME_SNAPSHOT/GET_STRUCTURE_SNAPSHOT,
 * which are per-account. Same shape as GET_AVAILABLE_SYMBOLS for exactly
 * that reason: nothing to parametrize.
 *
 * Answered entirely by the bridge from its own global news cache
 * (news/newsCache.ts) -- never forwarded to the EA (relay.ts's
 * forwardedToEa omits it; the EA has no concept of news at all). Read-only:
 * it places nothing and modifies nothing. Purely informational by design --
 * see docs/NEWS_FEED_PLAN.md's "What 'purely informational' buys, and what
 * it costs".
 */
export const getNewsSchema = {
  $id: "GET_NEWS",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
