/**
 * Max Lot ladder (Execution tab "Max Lot" mode): one trader action that opens
 * the biggest exposure the account can carry to a single stop. The app sizes
 * the whole ladder (android_app's max_lot_ladder_calculator.dart) and sends
 * the exact entry prices; the EA re-checks the money at risk and the margin
 * against its own live balance/tick values and refuses -- never trims -- a
 * ladder that would lose more than `riskPercent` of balance at `slPrice`.
 *
 * `levels[0]` is the market entry (the app's ask for BUY, bid for SELL). Every
 * later level is a BUY_LIMIT/SELL_LIMIT at that price; a level price has
 * already moved through by the time the EA sees it is sent at market instead,
 * which is a better fill and a smaller loss at the stop, never a larger one.
 * Every order carries `slPrice` and no TP.
 *
 * Deliberately NOT a DEPLOY_STRATEGY_X variant: that payload's
 * `totalRiskPercent` is capped at 20 (here 50 and 100 are the whole point) and
 * it only takes relative lot weights, so an exact lot per order would hinge
 * on rounding.
 */
export const deployMaxLotLadderSchema = {
  $id: "DEPLOY_MAX_LOT_LADDER",
  type: "object",
  additionalProperties: false,
  required: ["ladderId", "symbol", "direction", "slPrice", "riskPercent", "lotPerLevel", "levels", "refPrice"],
  properties: {
    ladderId: { type: "string", minLength: 1, maxLength: 64 },
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    direction: { type: "string", enum: ["BUY", "SELL"] },
    slPrice: { type: "number", exclusiveMinimum: 0 },
    /**
     * Only the two sizes the UI offers. An enum rather than a 0-100 range so
     * a stray value can't ask for, say, a 300% ladder.
     */
    riskPercent: { type: "integer", enum: [50, 100] },
    /**
     * The broker's minimum lot (0.01 in practice) while the order count can
     * still grow. Once the count hits the app's order cap or one-tick spacing,
     * the app raises this in whole volume steps to use the risk left over
     * (max_lot_ladder_calculator.dart). The 1-lot ceiling stays a per-order
     * safety bound; the EA re-checks loss and margin on the real lot.
     */
    lotPerLevel: { type: "number", exclusiveMinimum: 0, maximum: 1 },
    /**
     * Entry prices, nearest the market first. 500 mirrors the base-1000
     * width of the EA's magic-number encoding (MaxLotLadder.mqh's
     * MagicForLadderLevel), same as DEPLOY_STRATEGY_X's `gridLevels`.
     */
    levels: {
      type: "array",
      minItems: 1,
      maxItems: 500,
      items: { type: "number", exclusiveMinimum: 0 },
    },
    /** The app's quote when it built the ladder, for the EA's drift check and the log. */
    refPrice: { type: "number", exclusiveMinimum: 0 },
    /**
     * Set by the app for FULL (riskPercent 100) ladders only: the trader has
     * chosen to open this ladder even though the account's floating drawdown
     * is already past the bridge's drawdown ceiling. Honoured only on this
     * message type and only with riskPercent 100 -- see
     * risk/maxLotLadderGuard.ts's isLadderDrawdownOverride.
     */
    overrideGuard: { type: "string", enum: ["DRAWDOWN_LIMIT_EXCEEDED"] },
  },
} as const;
