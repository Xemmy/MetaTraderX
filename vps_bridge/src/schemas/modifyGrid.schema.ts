/**
 * Edits a live Strategy X grid in place -- the shared outer stop loss, the
 * tp1/tp2/tp3 bucket prices, and the volume of individual resting legs.
 *
 * Scoped to one deploy by `orderId` (the grid's deployId, same key
 * SET_RUNNER_ISOLATION/SET_GRID_RUN_MODE/RESET_ZONE use) rather than to a
 * ticket, for two reasons. A grid's outer SL is a property of the whole
 * ladder, not of any one leg -- every leg carries the same stop, and
 * changing it on one alone would break the equal-dollar-risk sizing the
 * deploy computed. And a Dormant/Pending grid has no tickets at all: its
 * ladder exists only in the EA's GridDeployInfo until price reaches it, so a
 * ticket-keyed command could never reach the case most worth fixing.
 *
 * `outerSL` is an absolute price, never a distance -- unlike MODIFY_SL_TP
 * there is no "pips" mode here, because a single ladder-wide stop has no
 * per-leg entry to be a distance from. Also like MODIFY_SL_TP, a stop can be
 * moved but never cleared: the EA rejects a non-positive `outerSL` rather
 * than leaving a grid unprotected (CLAUDE.md: "the EA must reject any order
 * sent without a Stop Loss").
 *
 * `tp1`/`tp2`/`tp3` re-price the three-level exit ladder. 0 clears that
 * bucket's take-profit, matching the "absent == 0 == no fixed TP" convention
 * DEPLOY_STRATEGY_X and GridDeployInfo already use.
 *
 * `legVolumes` resizes individual resting legs, addressed by their 0-based
 * `level` within the grid (the same index encoded in each leg's magic --
 * StrategyXGrid.mqh's MagicForGridLevel). Only pending legs can be resized;
 * an entry naming a level that has already filled is ignored, since MT5
 * offers no way to change a live position's volume short of closing part of
 * it (that is what SCALE_OUT is for). MT5 also offers no way to change a
 * *pending* order's volume in place -- TRADE_ACTION_MODIFY covers price/
 * sl/tp/expiration only -- so the EA implements this as a confirmed cancel
 * followed by a re-place at the same price. See StrategyXGrid.mqh's
 * grid-replace queue for how the gap between the two is closed.
 *
 * As everywhere else in this protocol, this schema only enforces shape. The
 * cross-field trading rules are the EA's, because only it knows the live
 * ladder:
 *   - `outerSL` must clear the ENTIRE ladder on the correct side for the
 *     grid's direction (below every level for a BUY, above for a SELL) --
 *     the same invariant HandleDeployStrategyX checks at deploy time;
 *   - each TP must clear every entry in its own bucket, likewise;
 *   - both must respect the broker's SYMBOL_TRADE_STOPS_LEVEL, and neither
 *     can be applied to a leg inside SYMBOL_TRADE_FREEZE_LEVEL;
 *   - a grid mid-cycle-close (`closingCycle`) is refused outright: its legs
 *     are already being torn down and anything written would be overwritten
 *     by the recycle;
 *   - `legVolumes[].level` is validated against the grid's own gridLevels,
 *     not the bound below, and each volume is normalized to the broker's lot
 *     step and clamped to InpMaxLotCap. The bound below is wider than that --
 *     999, the safe range of the EA's base-1000 magic-number encoding
 *     (MagicForGridLevel/ParseGridMagic in StrategyXGrid.mqh) -- rather than
 *     the deploy ceiling, since a resize addresses a level index that must
 *     stay representable by the encoding regardless of what any one deploy
 *     asked for.
 *
 * The bridge additionally re-checks the resulting total risk across the
 * grid's open AND pending legs before this ever reaches the EA
 * (risk/gridModifyRiskGuard.ts) -- widening a shared stop raises the risk on
 * legs that are already filled, not just on the resting ones.
 */
export const modifyGridSchema = {
  $id: "MODIFY_GRID",
  type: "object",
  additionalProperties: false,
  required: ["orderId"],
  // At least one thing must actually change -- a payload naming only a grid
  // is a no-op that would still cost a full EA sweep of every order and
  // position it owns.
  anyOf: [
    { required: ["outerSL"] },
    { required: ["tp1"] },
    { required: ["tp2"] },
    { required: ["tp3"] },
    { required: ["legVolumes"] },
    { required: ["legPrices"] },
  ],
  properties: {
    orderId: { type: "string", minLength: 1, maxLength: 64 },
    outerSL: { type: "number", exclusiveMinimum: 0 },
    // 0 clears that bucket's take-profit; any positive price re-prices it.
    tp1: { type: "number", minimum: 0 },
    tp2: { type: "number", minimum: 0 },
    tp3: { type: "number", minimum: 0 },
    legVolumes: {
      type: "array",
      minItems: 1,
      // Mirrors DEPLOY_STRATEGY_X's gridLevels ceiling. The EA clamps again
      // to its own stricter InpMaxGridLevels, and rejects any level index
      // beyond the grid's actual level count.
      maxItems: 500,
      items: {
        type: "object",
        additionalProperties: false,
        required: ["level", "volume"],
        properties: {
          level: { type: "integer", minimum: 0, maximum: 999 },
          volume: { type: "number", exclusiveMinimum: 0, maximum: 100 },
        },
      },
    },
    // Re-spacing: moves individual RESTING legs to new entry prices, same
    // level addressing as legVolumes. The EA modifies each pending order in
    // place (TRADE_ACTION_MODIFY keeps the ticket), skips legs that already
    // filled, and refuses a price on the wrong side of the outer stop or
    // across the market -- see RepriceGridLegs in StrategyXGrid.mqh.
    legPrices: {
      type: "array",
      minItems: 1,
      maxItems: 500,
      items: {
        type: "object",
        additionalProperties: false,
        required: ["level", "price"],
        properties: {
          level: { type: "integer", minimum: 0, maximum: 999 },
          price: { type: "number", exclusiveMinimum: 0 },
        },
      },
    },
  },
} as const;
