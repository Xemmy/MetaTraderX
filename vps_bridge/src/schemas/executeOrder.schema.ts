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
    // 100 -> 1000: mt5_ea's InpMaxLotCap can now go to 0 (unlimited, see
    // docs/DRAWDOWN_AND_LOTCAP_PLAN.md) with oversized orders split EA-side
    // against the broker's own SYMBOL_VOLUME_MAX rather than truncated --
    // a bound left at 100 would make anything above it unreachable from the
    // app regardless of what the EA is configured to accept. Still a real
    // sanity ceiling, not itself "unlimited": this guards against a stray
    // extra digit reaching the wire, the EA's own caps are the actual
    // safety boundary (per this schema's stance elsewhere -- see
    // setEaConfig.schema.ts).
    volume: { type: "number", exclusiveMinimum: 0, maximum: 1000 },
    stopLoss: { type: "number", exclusiveMinimum: 0 },
    takeProfit: { type: "number", exclusiveMinimum: 0 },
    comment: { type: "string", maxLength: 256 },
    price: { type: "number", exclusiveMinimum: 0 },
    /**
     * Copy trade to a DIFFERENT broker: `stopLoss`/`takeProfit` were priced
     * off the source account's feed and `price` is that feed's quote. The EA
     * (3.30+) shifts both stops by (its own entry - `price`) so the stop
     * DISTANCE -- and so the risk the lot was sized for -- survives a feed
     * offset between brokers. Requires `price`; the EA refuses the order
     * rather than send an un-shifted stop when either is missing. Because
     * `price` is then a reference from another feed, not this terminal's
     * quote, wsServer.ts skips the slippage guard for these orders.
     */
    reanchorStops: { type: "boolean" },
    /** "Trade Anyway": waives the max-slippage guard for this one order. Only that guard is overridable here. */
    overrideGuard: { type: "string", enum: ["SLIPPAGE_EXCEEDED"] },
  },
} as const;
