/**
 * Pauses a Zone: cancels its unfilled limit orders and stops any reentry. Open positions keep their broker SL/TP. Protective, so the trading plan and the capability gate never refuse it and the app may queue it while offline.
 */
export const pauseTradeZoneSchema = {
  $id: "PAUSE_TRADE_ZONE",
  type: "object",
  additionalProperties: false,
  required: ["zoneId"],
  properties: {
    zoneId: { type: "string", pattern: "^tz-[A-Za-z0-9_-]{1,61}$" },
  },
} as const;
