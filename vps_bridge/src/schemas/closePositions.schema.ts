/**
 * One-shot: fully closes an explicit LIST of positions (Android -> EA).
 *
 * Backs the per-pair "Close Top / Bottom N" control: the app ranks one
 * symbol's legs by entry price, shows the trader exactly which legs that
 * selects, and sends those tickets. The EA deliberately does NOT re-rank on
 * arrival -- a grid leg filling between the tap and the frame reaching MT5
 * would shift the ranking and close a leg the trader never saw. A stale
 * ticket fails safe (counted as notFound); it is never retargeted.
 *
 * Per ticket the EA applies CLOSE_POSITION's scope check (IsCommandableMagic)
 * plus CLOSE_ALL's rescue stance (a rescue-adopted leg is skipped, never
 * pulled out from under a live hedge). The outcome comes back as
 * CLOSE_POSITIONS_RESULT.
 */
export const closePositionsSchema = {
  $id: "CLOSE_POSITIONS",
  type: "object",
  additionalProperties: false,
  required: ["tickets"],
  properties: {
    // maxItems is a usability ceiling (one pair's grid), not a safety limit.
    tickets: {
      type: "array",
      minItems: 1,
      maxItems: 50,
      uniqueItems: true,
      items: { type: "integer", minimum: 1 },
    },
    /** Log label only, e.g. "CLOSE_TOP_2" -- same shape as CLOSE_POSITION's reason. */
    reason: { type: "string", maxLength: 64 },
  },
} as const;
