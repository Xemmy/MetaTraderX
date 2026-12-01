/**
 * Deploys a Strategy X price-range grid: the EA splits [rangeStart, rangeEnd]
 * into `gridLevels` evenly spaced legs, all on the same side (`direction`),
 * sizes each leg for equal dollar risk (not equal lots -- each level's
 * distance to the single shared `outerSL` differs, so an even lot split
 * would give each level a different actual risk), and attaches `outerSL` to
 * every leg as a hard disaster-backup stop (CLAUDE.md: "the EA must reject
 * any order sent without a Stop Loss").
 *
 * `direction` is required and applies to every level uniformly -- a BUY
 * leg's stop must sit below its entry and a SELL leg's must sit above, so a
 * single shared `outerSL` can only ever be valid for one side. The EA
 * additionally rejects any deploy whose `outerSL` isn't strictly beyond the
 * whole range on the correct side for `direction` (below the range for BUY,
 * above it for SELL).
 *
 * `totalRiskPercent` is additionally checked against the bridge's own
 * account-risk ceiling in `risk/gridRiskGuard.ts` before this ever reaches
 * the EA -- independent of the EA's own hard lot cap.
 *
 * `tp1`/`tp2`/`tp3` are an optional three-level exit ladder (see
 * ModifySlTpPayload-style comment in types.ts): each is just a positive
 * price at the schema level -- the EA is the one that validates a given
 * price actually clears every entry in its bucket for `direction`, same as
 * `outerSL`.
 *
 * Scalp Grid mode adds `gridTpPercent`, `gridTrailArmPercent`,
 * `gridTrailGiveBackPercent`, `gridCycles` and `autoRecenter` below. All five
 * are optional and all five default to "off" in the EA, so a payload that
 * omits them deploys exactly as it did before they existed. Unlike
 * `tp1`/`tp2`/`tp3`, which the broker enforces per leg, these are evaluated by
 * the EA itself on its OnTimer sweep (StrategyXGrid.mqh's GridProfitUpdate)
 * and act on the grid as a whole.
 */
export const deployStrategyXSchema = {
  $id: "DEPLOY_STRATEGY_X",
  type: "object",
  additionalProperties: false,
  required: ["deployId", "symbol", "direction", "rangeStart", "rangeEnd", "gridLevels", "outerSL", "totalRiskPercent"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    direction: { type: "string", enum: ["BUY", "SELL"] },
    rangeStart: { type: "number", exclusiveMinimum: 0 },
    rangeEnd: { type: "number", exclusiveMinimum: 0 },
    // Mirrors the EA's InpMaxGridLevels ceiling (StrategyXGrid.mqh, default
    // 500) and the base-1000 width of its magic-number encoding
    // (MagicForGridLevel/ParseGridMagic) -- see modifyGrid.schema.ts's
    // `legVolumes[].level` for the same bound from the other direction.
    gridLevels: { type: "integer", minimum: 2, maximum: 500 },
    outerSL: { type: "number", exclusiveMinimum: 0 },
    /**
     * At most 20 for an ordinary grid. 50 and 100 exist only for a fixed-lot
     * grid that names the matching `riskTier` (HALF/FULL). JSON Schema can't
     * pair two fields, so wsServer.ts and the EA each enforce that pairing
     * (risk/gridRiskGuard.ts's checkGridRiskTier).
     */
    totalRiskPercent: { type: "number", exclusiveMinimum: 0, maximum: 100 },
    tp1: { type: "number", exclusiveMinimum: 0 },
    tp2: { type: "number", exclusiveMinimum: 0 },
    tp3: { type: "number", exclusiveMinimum: 0 },
    /**
     * Scalp Grid per-grid profit target: close every leg of THIS grid once
     * its own combined floating P&L (profit + swap + commission, summed over
     * that grid's magics only -- StrategyXGrid.mqh's
     * ComputeGridFloatingProfit) reaches this percent of account balance.
     *
     * Deliberately a percent rather than a money amount: the EA re-resolves
     * it against the live balance at the start of every cycle, so a target
     * still means the same thing on cycle 5 as it did on cycle 1. Omitted or
     * 0 disables the target entirely.
     *
     * Scoped to one grid, unlike SET_BASKET_TARGET, which measures every
     * position the EA owns and flattens all of them via NUKE_ALL.
     *
     * The 5% ceiling here is the schema's outer bound; the EA additionally
     * clamps to its own InpMaxGridTpPercent input, which can only ever be
     * more restrictive.
     */
    gridTpPercent: { type: "number", exclusiveMinimum: 0, maximum: 5 },
    /**
     * Scalp Grid give-back lock, part 1 of 2: the peak floating profit (as a
     * percent of balance, same resolution rule as `gridTpPercent`) this grid
     * must reach before the lock arms. Below it the lock does nothing, so a
     * grid that never gets meaningfully green is never closed by it.
     *
     * Independent of `gridTpPercent` -- set both to bank at the target but
     * still protect a cycle that stalls short of it, or set only this one to
     * run purely on the trail. Omitted or 0 disables the lock.
     */
    gridTrailArmPercent: { type: "number", exclusiveMinimum: 0, maximum: 5 },
    /**
     * Scalp Grid give-back lock, part 2 of 2: once armed, close the whole
     * grid when it has given back this percent of its own peak floating
     * profit. A percent of peak rather than a fixed money give-back (which is
     * what the account-wide SET_BASKET_EQUITY_TRAIL uses) so the allowance
     * scales with how good the cycle actually got.
     *
     * Only meaningful alongside `gridTrailArmPercent`; on its own it never
     * fires, since the lock has to arm first.
     */
    gridTrailGiveBackPercent: { type: "number", exclusiveMinimum: 0, exclusiveMaximum: 100 },
    /**
     * Scalp Grid auto-recycle: total cycles this deploy may run, including
     * the first one. 1 (or omitted) is the historical one-shot behaviour --
     * the grid runs once and is done.
     *
     * A cycle only ever recycles after the grid closed on its own
     * `gridTpPercent` target or give-back lock. Legs stopping out at
     * `outerSL`, a manual CLOSE_ALL/NUKE_ALL, and the EA's equity kill-switch
     * all empty the grid without consuming or triggering a cycle.
     *
     * Note that the bridge's guards (checkGridRisk,
     * checkGridMarginRequirement, checkMarketRegimeForGrid,
     * checkDailyLossLimit) run once when this payload arrives and are NOT
     * re-consulted on each recycle -- see the doc comment in
     * risk/gridRiskGuard.ts for what does bound them.
     */
    gridCycles: { type: "integer", minimum: 1, maximum: 10 },
    /**
     * Scalp Grid ladder re-anchoring: when true, the EA slides the whole
     * ladder onto the live tick at the instant it deploys (and again at the
     * start of each recycle), preserving the range width and outer-SL offset
     * distance exactly as sent.
     *
     * Only the ladder's position is re-derived, never its shape. That
     * preserves whatever the trader hand-tuned in the app, and it keeps
     * checkGridMarginRequirement's estimate honest -- per-level lot size is
     * driven by |levelPrice - outerSL|, which a pure translation leaves
     * unchanged.
     */
    autoRecenter: { type: "boolean" },
    /**
     * Names one guard the trader has deliberately chosen to override for
     * this deploy ("Trade Anyway"). Enumerated rather than free-form so an
     * unrecognised -- or capital-protection -- code is rejected here at the
     * boundary; risk/overridableGuards.ts re-checks it against the same
     * allow-list before honouring it. Every guard other than the one named
     * still runs.
     */
    overrideGuard: { type: "string", enum: ["MARKET_REGIME_TRENDING"] },
    /**
     * Opt-in Chandelier ATR trailing stop for this deploy's positions
     * (mt5_ea's UpdateChandelierTrail). Armed for the whole deploy, so
     * whichever legs actually fill get trailed as soon as they exist. The
     * ATR period/multiplier/timeframe are EA inputs, not per-deploy.
     */
    trailingStop: { type: "boolean" },
    /**
     * Lot split across the ladder: one relative weight per level, index 0 =
     * the level NEAREST current market (the range's top edge for a BUY grid,
     * its bottom edge for a SELL grid), running outward. Weights are shares,
     * not lots: [1, 1] is a 50/50 split, [1, 1, 1] is 33/33/33, [50, 30, 20]
     * front-loads the near level.
     *
     * The split never changes how much is risked, only where: the EA scales
     * the weights so that every leg stopping out at `outerSL` together loses
     * exactly `totalRiskPercent` of balance, the same budget the default
     * split spends, and its existing risk-budget cutoff still skips any leg
     * that would breach it after lot-step rounding.
     *
     * Omitted means the historical equal-RISK split (each level risks the
     * same money, so levels nearer the stop carry more lots) -- which is also
     * why this is optional: an EA build older than 3.20 ignores it.
     *
     * Length must equal `gridLevels`; JSON Schema can't compare the two, so
     * wsServer.ts enforces that before the deploy is forwarded. The 100
     * ceiling is a usability bound on a relative weight, not a safety limit.
     */
    lotWeights: {
      type: "array",
      minItems: 2,
      maxItems: 500,
      items: { type: "number", exclusiveMinimum: 0, maximum: 100 },
    },
    /**
     * Fixed lot for every leg ("0.05 per order"). The app picks `gridLevels`
     * as the most legs that fit `totalRiskPercent` at `outerSL` and still
     * leave the account above the broker's stop-out there
     * (fixed_lot_grid_calculator.dart). `totalRiskPercent` stays required and
     * becomes the CEILING: the EA sums lot x distance to the stop over every
     * leg and refuses the whole grid -- never trims it -- when that is over
     * the ceiling, when the lot is not a valid broker volume, or when the
     * EA's lot cap would shrink it. Not combinable with `lotWeights`. The
     * 1-lot ceiling is the same per-order bound DEPLOY_MAX_LOT_LADDER uses.
     */
    lotPerLevel: { type: "number", exclusiveMinimum: 0, maximum: 1 },
    /**
     * How many take-profit parts the ladder is split into. 3 (the default)
     * is the TP1/TP2/TP3 thirds. 4 adds a last quarter with no take profit,
     * a runner ("TP4 open"): the levels are split into quarters by index
     * (level 0 = the range's low edge), so the runner is the highest-priced
     * quarter. It keeps the shared outer stop and is moved to breakeven by
     * the TP1 trigger like any other winner.
     */
    tpParts: { type: "integer", enum: [3, 4] },
    /**
     * HALF (50) or FULL (100): the trader has chosen to risk that share of
     * the balance on this one grid, the same two sizes DEPLOY_MAX_LOT_LADDER
     * offers. Requires `lotPerLevel` and a `totalRiskPercent` of exactly 50
     * or 100, and no Scalp Grid recycling (`gridCycles` > 1). A FULL grid
     * pauses the EA's equity kill-switch while any of its legs is live, as a
     * FULL ladder does. An enum rather than a free percent so a stray value
     * can't ask for, say, a 70% grid.
     */
    riskTier: { type: "string", enum: ["HALF", "FULL"] },
  },
} as const;
