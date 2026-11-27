/**
 * Places a Zone: a Buy or Sell price band on one symbol. The EA sends an
 * equal-risk ladder of broker LIMIT orders inside the band at once
 * (mt5_ea/TradeZones.mqh), every leg sharing the trader's stop loss and take
 * profit. It is persisted on the EA and survives restarts.
 *
 * Direction fixes which edge is "near": a BUY_ZONE sits below the market (near
 * edge = upperPrice, far edge = lowerPrice), a SELL_ZONE above it. The wire
 * carries explicit `stopLoss`/`takeProfit` PRICES, never R-multiples, so the
 * order sends exactly what the trader saw on the form. Both are required: an
 * order without a stop loss is never sent. Their geometry (stop beyond the
 * far edge, take profit beyond the near edge, price outside the zone) cannot
 * be expressed in JSON Schema, so `risk/tradeZoneGuard.ts` and the EA each
 * check it independently.
 *
 * `totalRiskPercent` is the share of balance lost if every leg of ONE ladder
 * hits the stop. Only one ladder is live at a time (reentries re-place it
 * after a take profit, never alongside), so exposure never exceeds it. It is
 * also checked against the bridge's account-risk ceiling (`checkGridRisk`).
 *
 * Optional fields are optional so an older app can deploy with the required
 * ones; the EA falls back to its own defaults. Absent means default, never
 * `null`: the EA reads a JSON null as 0.
 */
export const deployTradeZoneSchema = {
  $id: "DEPLOY_TRADE_ZONE",
  type: "object",
  additionalProperties: false,
  required: ["zoneId", "symbol", "direction", "lowerPrice", "upperPrice", "stopLoss", "takeProfit", "totalRiskPercent"],
  properties: {
    /** The `tz-` prefix keeps a zoneId from ever equalling a grid deployId, which MODIFY_SL_TP and the Chandelier trail match by orderId. */
    zoneId: { type: "string", pattern: "^tz-[A-Za-z0-9_-]{1,61}$" },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    direction: { type: "string", enum: ["BUY_ZONE", "SELL_ZONE"] },
    lowerPrice: { type: "number", exclusiveMinimum: 0 },
    upperPrice: { type: "number", exclusiveMinimum: 0 },
    stopLoss: { type: "number", exclusiveMinimum: 0 },
    takeProfit: { type: "number", exclusiveMinimum: 0 },
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 20 },
    /** Limit orders in the ladder. Default 3 on the EA. */
    tranches: { type: "integer", minimum: 1, maximum: 5 },
    /**
     * Scalping reentries: after every leg of a fill closes at TP, the EA
     * re-places the same ladder, up to this many times. A stop-loss close
     * ends the zone, so a losing zone can never reload. Default 0.
     */
    reentries: { type: "integer", minimum: 0, maximum: 5 },
    /** Notify (bridge Telegram/Discord + app) when price comes within `approachPips` and on the first fill. Never changes what is sent. */
    alert: { type: "boolean" },
    approachPips: { type: "number", exclusiveMinimum: 0, maximum: 5000 },
    /** Epoch ms. The resting limits get this as their broker expiry and the zone ends as EXPIRED. */
    expiresAt: { type: "integer", exclusiveMinimum: 0 },
    /** Create the zone without placing orders until RESUME_TRADE_ZONE. */
    startPaused: { type: "boolean" },
  },
} as const;
