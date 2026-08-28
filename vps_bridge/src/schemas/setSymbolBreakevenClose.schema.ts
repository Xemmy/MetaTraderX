/**
 * Arms/disarms Symbol Breakeven Auto-Close for ONE symbol: once that
 * symbol's own floating profit (this EA's positions on it, price + swap +
 * commission) clears the effective threshold, the EA closes every position
 * it owns on that symbol -- and only that symbol, never the whole basket
 * (contrast SET_BASKET_TARGET). One-shot -- re-send to arm the next
 * position on that symbol.
 *
 * The effective threshold is max(targetProfitMoney, buffer):
 *   - `flatFloor`/`spreadMult`/`pctOfPrice` size the slippage BUFFER, same
 *     as before. They are optional per-arm overrides of the EA's own
 *     compiled defaults, resolved and SNAPSHOTTED into the arming the
 *     moment it lands -- a later change to the EA's defaults never moves an
 *     already-armed symbol's threshold. See mt5_ea/README.md's Symbol
 *     Breakeven Auto-Close section for the buffer's full shape.
 *   - `targetProfitMoney` is the trader's OWN dollar target for this
 *     symbol. It can raise the trigger above the buffer, but can never
 *     lower it below -- the buffer always stays a floor, so a target set
 *     too low can never cause a below-cost close. 0/absent means
 *     buffer-only, identical to this command's behavior before this field
 *     existed.
 *
 * THE HONEST LIMIT, stated here because it must never be silently assumed
 * away: the buffer makes closing at a loss UNLIKELY AND BOUNDED under
 * normal conditions. It cannot GUARANTEE one never happens -- a genuine
 * price gap can still slip past it.
 */
export const setSymbolBreakevenCloseSchema = {
  $id: "SET_SYMBOL_BREAKEVEN_CLOSE",
  type: "object",
  additionalProperties: false,
  required: ["symbol", "enabled"],
  properties: {
    symbol: { type: "string", minLength: 1, maxLength: 32 },
    enabled: { type: "boolean" },
    /** Account-currency floor the buffer never falls below -- covers unaccrued closing commission. */
    flatFloor: { type: "number", exclusiveMinimum: 0 },
    /** Multiplier on the live spread-crossing cost across every leg on the symbol. 0 disables this term. */
    spreadMult: { type: "number", minimum: 0, maximum: 20 },
    /** Scale-free slippage floor as a fraction of each leg's own entry price (0.001 = 0.1%). 0 disables this term. */
    pctOfPrice: { type: "number", minimum: 0, maximum: 0.05 },
    /** Trader's own $ profit target for this symbol. Effective trigger is max(this, the buffer). 0/absent = buffer-only. */
    targetProfitMoney: { type: "number", minimum: 0 },
  },
} as const;
