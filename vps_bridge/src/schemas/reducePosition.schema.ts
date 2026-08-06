/**
 * One-shot: partially closes `percent` of ONE named position's volume.
 *
 * The per-ticket counterpart to SCALE_OUT, which applies a single percent
 * to every position the EA owns and so cannot trim one trade. Also the
 * honest netting-account answer to "reduce this position": on a netting
 * account an opposite-side order IS a partial close, so this does what a
 * hedge control would appear to do there, under a label that matches.
 *
 * The EA accepts this on a position it owns, or on an unmanaged
 * (hand-opened) one the trader has explicitly adopted via RESCUE_HEDGE.
 * Anything else is refused with a log -- the EA never partially closes a
 * position nobody asked it to touch.
 *
 * A percent whose resulting volume rounds below the broker's minimum falls
 * back to closing that minimum rather than silently doing nothing (the
 * Error 4756 case); one that rounds to at least the full volume closes the
 * position outright.
 */
export const reducePositionSchema = {
  $id: "REDUCE_POSITION",
  type: "object",
  additionalProperties: false,
  required: ["ticket", "percent"],
  properties: {
    ticket: { type: "integer", minimum: 1 },
    percent: { type: "number", exclusiveMinimum: 0, maximum: 100 },
  },
} as const;
