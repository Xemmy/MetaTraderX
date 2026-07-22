export const accountInfoSchema = {
  $id: "ACCOUNT_INFO",
  type: "object",
  additionalProperties: false,
  required: ["broker", "accountId", "balance", "equity", "currency", "leverage", "server"],
  properties: {
    broker: { type: "string", minLength: 1, maxLength: 64 },
    accountId: { type: "string", minLength: 1, maxLength: 64 },
    balance: { type: "number" },
    equity: { type: "number" },
    currency: { type: "string", minLength: 3, maxLength: 3 },
    leverage: { type: "integer", minimum: 1 },
    server: { type: "string", minLength: 1, maxLength: 128 },
  },
} as const;
