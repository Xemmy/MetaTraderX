export const tradeUpdateSchema = {
  $id: "TRADE_UPDATE",
  type: "object",
  additionalProperties: false,
  required: ["orderId", "ticket", "status", "timestamp"],
  properties: {
    orderId: { type: "string", minLength: 1, maxLength: 64 },
    ticket: { type: "integer" },
    status: { type: "string", enum: ["FILLED", "PARTIAL", "REJECTED", "CLOSED", "MODIFIED"] },
    price: { type: "number" },
    volume: { type: "number" },
    timestamp: { type: "integer" },
    /** "A-Scalp" | "B-Structure" | "C-Runner", omitted when not known (e.g. an early rejection). */
    tranche: { type: "string", maxLength: 32 },
    /** Realized P&L for this specific deal; 0 on entry fills. */
    profit: { type: "number" },
    commission: { type: "number" },
    swap: { type: "number" },
    /** Ms from the EA's own OrderSendAsync submit to this deal, when the EA initiated it (order entry or manual close). Omitted for broker/server-triggered events (TP/SL/trail). */
    latencyMs: { type: "integer", minimum: 0 },
    /** Phase 7 end-to-end execution trace, see TradeUpdatePayload's doc comment in schemas/types.ts. All optional, present only on a traceable entry fill. */
    tMobileSentMs: { type: "integer", minimum: 0 },
    tVpsReceivedMs: { type: "integer", minimum: 0 },
    tEaReceivedMs: { type: "integer", minimum: 0 },
    tBrokerFilledMs: { type: "integer", minimum: 0 },
    executionLatencyMs: { type: "integer", minimum: 0 },
    /** Why a REJECTED update was refused (EA validation text or broker comment). Omitted on every other status. */
    reason: { type: "string", maxLength: 200 },
    /** Broker trade-server return code behind a REJECTED order, when there is one. */
    retcode: { type: "integer" },
  },
} as const;
