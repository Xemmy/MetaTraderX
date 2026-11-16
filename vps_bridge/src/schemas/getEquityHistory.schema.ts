/** Fewest and most chart points one GET_EQUITY_HISTORY may ask for. */
export const EQUITY_HISTORY_MIN_POINTS = 10;
export const EQUITY_HISTORY_MAX_POINTS = 2000;

/**
 * Widest day-boundary shift a request may ask for, in minutes from UTC.
 * -12:00 to +14:00 are the extremes real time zones use; anything outside
 * that is a client bug, not a place.
 */
export const EQUITY_HISTORY_MIN_DAY_OFFSET_MINUTES = -720;
export const EQUITY_HISTORY_MAX_DAY_OFFSET_MINUTES = 840;

/**
 * Equity history request: "what has this account's balance and equity done
 * over time?" (persistence/equityJournal.ts). Answered by the bridge itself
 * from the samples it recorded off the EA's own ACCOUNT_INFO stream -- never
 * forwarded to the EA (relay.ts's forwardedToEa omits it), the same
 * "bridge-native read" shape as GET_TRADE_HISTORY.
 *
 * All three fields are optional, so an empty payload is a valid "everything
 * you have, in UTC days" request.
 *
 * - `since`: epoch ms; only samples at or after it are returned.
 * - `maxPoints`: how many chart points the reply may carry. The bridge
 *   merges neighbouring samples down to this, keeping each merged group's
 *   high and low, so a year fits a phone chart without losing its extremes.
 *   A usability bound, not a safety one.
 * - `dayOffsetMinutes`: where a "day" starts, as minutes east of UTC. The
 *   phone sends its own zone so a calendar day matches the trader's; a
 *   prop-firm reset hour is the same field with another value.
 */
export const getEquityHistorySchema = {
  $id: "GET_EQUITY_HISTORY",
  type: "object",
  additionalProperties: false,
  properties: {
    since: { type: "number", minimum: 0 },
    maxPoints: { type: "integer", minimum: EQUITY_HISTORY_MIN_POINTS, maximum: EQUITY_HISTORY_MAX_POINTS },
    dayOffsetMinutes: {
      type: "integer",
      minimum: EQUITY_HISTORY_MIN_DAY_OFFSET_MINUTES,
      maximum: EQUITY_HISTORY_MAX_DAY_OFFSET_MINUTES,
    },
  },
} as const;
