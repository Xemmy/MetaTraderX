/**
 * Resumes a paused Zone by re-placing its limit ladder through the same pre-check as a new deploy (the EA refuses it if price is now inside the zone). It opens new exposure, so the trading plan and the drawdown / daily-loss guards apply. It does not consume a reentry.
 */
export const resumeTradeZoneSchema = {
  $id: "RESUME_TRADE_ZONE",
  type: "object",
  additionalProperties: false,
  required: ["zoneId"],
  properties: {
    zoneId: { type: "string", pattern: "^tz-[A-Za-z0-9_-]{1,61}$" },
  },
} as const;
