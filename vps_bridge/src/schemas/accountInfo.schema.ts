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
    // Phase RISK: ACCOUNT_MARGIN_FREE, used by the bridge's Free Margin
    // Ratio guard (risk/gridRiskGuard.ts's checkGridMarginRequirement).
    // Optional since ACCOUNT_INFO is never actually validated against this
    // schema on the live EA->bridge->app path (see schemas/types.ts's
    // AccountInfoPayload doc comment) -- declared here purely so the shape
    // stays honest if that ever changes.
    marginFree: { type: "number" },
    // Rescue Hedge gate -- see AccountInfoPayload's doc comment. Optional for
    // the same reason marginFree is: an older EA build omits it, and the app
    // fails closed (hides the hedge control) rather than guessing.
    marginMode: { type: "string", enum: ["HEDGING", "NETTING", "EXCHANGE", "UNKNOWN"] },
    hedgingSupported: { type: "boolean" },
    // DEMO/LIVE badge -- see AccountInfoPayload.tradeMode. Optional: EA
    // builds older than 4.23 omit it and the app shows "unknown".
    tradeMode: { type: "string", enum: ["DEMO", "CONTEST", "REAL"] },
  },
} as const;
