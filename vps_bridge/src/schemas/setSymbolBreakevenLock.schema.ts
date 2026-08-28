/**
 * Arms/disarms Symbol Breakeven SL-Lock for ONE symbol: once that symbol's
 * own floating profit (this EA's positions on it, price + swap +
 * commission) clears `thresholdMoney`, the EA moves the stop loss of every
 * winning leg it owns on that symbol to its own fee-inclusive breakeven
 * price -- and only that symbol, never the whole basket.
 *
 * This is a DIFFERENT mechanism from SET_EA_CONFIG's `globalBreakeven`
 * group (Global Basket Breakeven): that one is basket-wide, summing every
 * symbol's floating profit against one Settings-level threshold. This one
 * is scoped to a single symbol with its own threshold, set from that
 * symbol's own card. Neither one ever closes a position -- see
 * setSymbolBreakevenClose.schema.ts's `targetProfitMoney` for the control
 * that actually closes.
 *
 * Unlike Symbol Breakeven Auto-Close, this rule does NOT vanish once fired
 * -- the position is still open after its SL moves, so BASKET_STATUS keeps
 * reporting the armed symbol with `locked: true` rather than dropping it.
 * Re-send with `enabled: true` to re-arm (resets `locked` to false).
 */
export const setSymbolBreakevenLockSchema = {
  $id: "SET_SYMBOL_BREAKEVEN_LOCK",
  type: "object",
  additionalProperties: false,
  required: ["symbol", "enabled"],
  properties: {
    symbol: { type: "string", minLength: 1, maxLength: 32 },
    enabled: { type: "boolean" },
    /** Dollar profit on THIS symbol that triggers the SL-lock. Required (EA-side) when enabled=true. */
    thresholdMoney: { type: "number", minimum: 0 },
  },
} as const;
