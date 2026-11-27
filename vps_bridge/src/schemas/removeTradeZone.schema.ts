/**
 * Removes a Zone. Its unfilled limit orders are always cancelled. Open
 * positions are closed only with `closePositions: true` (default false:
 * removing a zone must never close a trade the trader did not explicitly ask
 * to close); otherwise the zone stays listed as REMOVING until flat so the
 * legs keep their zoneId. Not queued offline: a late close is a surprise close.
 */
export const removeTradeZoneSchema = {
  $id: "REMOVE_TRADE_ZONE",
  type: "object",
  additionalProperties: false,
  required: ["zoneId"],
  properties: {
    zoneId: { type: "string", pattern: "^tz-[A-Za-z0-9_-]{1,61}$" },
    closePositions: { type: "boolean" },
  },
} as const;
