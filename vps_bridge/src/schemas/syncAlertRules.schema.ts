/**
 * Bridge-side alerts: "here is my full set of price/trend/P&L alert rules".
 * A full snapshot that replaces the bridge's stored set wholesale, same
 * resend-the-whole-list shape as SUBSCRIBE_SYMBOLS, so the app never has to
 * track adds/edits/deletes against what the bridge last saw.
 *
 * Answered by the bridge (wsServer.ts stores it via alerts/alertRuleStore.ts
 * and ACKs) -- never forwarded to the EA (relay.ts's forwardedToEa omits
 * it). The bridge evaluates these rules against the TICK/MARKET_REGIME/
 * BASKET_STATUS frames it already relays, around the clock, so a rule can
 * still fire while the app is closed (delivered via the Telegram/Discord
 * channel in notifications/criticalEventNotifier.ts). Informational only:
 * a firing rule places, closes and modifies nothing.
 *
 * The edge-trigger state (`conditionMet`) is owned by the bridge and
 * deliberately absent here. `lastFiredAt` does travel, as the app's
 * acknowledgement: a one-shot rule that fired while the app was closed is
 * kept disabled until the app sends a `lastFiredAt` at least as recent as
 * that fire (see alertRuleStore.ts's replaceAll). Without it, the app's
 * stale `enabled: true` on reconnect would silently re-arm a rule that
 * already fired.
 *
 * The 100-rule cap is a usability ceiling, not a safety one: it bounds the
 * per-tick evaluation loop and the persisted file, far above what a trader
 * curates by hand.
 */
export const syncAlertRulesSchema = {
  $id: "SYNC_ALERT_RULES",
  type: "object",
  additionalProperties: false,
  required: ["rules"],
  properties: {
    rules: {
      type: "array",
      maxItems: 100,
      items: {
        type: "object",
        additionalProperties: false,
        required: ["id", "symbol", "kind", "direction", "threshold", "enabled", "oneShot", "cooldownSeconds"],
        properties: {
          id: { type: "string", minLength: 1, maxLength: 64 },
          symbol: { type: "string", minLength: 1, maxLength: 16 },
          kind: { type: "string", enum: ["priceCross", "percentMove", "trendFlip", "pnlThreshold"] },
          direction: { type: "string", enum: ["up", "down"] },
          // Price, percent or money depending on `kind` -- unbounded in sign
          // because a pnlThreshold can legitimately be a loss (negative).
          threshold: { type: "number" },
          // percentMove's snapshotted "from here" price; a non-positive
          // anchor can't define a percent move.
          anchorPrice: { type: "number", exclusiveMinimum: 0 },
          enabled: { type: "boolean" },
          oneShot: { type: "boolean" },
          // Up to a week; 0 means "edge-trigger alone".
          cooldownSeconds: { type: "integer", minimum: 0, maximum: 604800 },
          // Epoch ms of the last fire the app knows about. Optional: a rule
          // that never fired has none.
          lastFiredAt: { type: "integer", minimum: 0 },
        },
      },
    },
  },
} as const;
