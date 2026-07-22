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
  },
} as const;
