/**
 * `stopLoss` is required: the bridge rejects SL-less orders before they ever
 * reach the EA, in addition to the EA's own hard rejection.
 *
 * `price` is optional and purely advisory to the bridge's max-slippage guard
 * (risk/slippageGuard.ts): the client's observed price at submit time, so a
 * stale order that's drifted too far from the current broker tick can be
 * rejected before it reaches the EA. Omitting it just skips that guard.
 */
export const executeOrderSchema = {
  $id: "EXECUTE_ORDER",
  type: "object",
  additionalProperties: false,
  required: ["orderId", "symbol", "side", "volume", "stopLoss"],
  properties: {
    orderId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    side: { type: "string", enum: ["BUY", "SELL"] },
    volume: { type: "number", exclusiveMinimum: 0, maximum: 100 },
    stopLoss: { type: "number", exclusiveMinimum: 0 },
    takeProfit: { type: "number", exclusiveMinimum: 0 },
    comment: { type: "string", maxLength: 256 },
    price: { type: "number", exclusiveMinimum: 0 },
  },
} as const;
