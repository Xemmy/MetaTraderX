/**
 * Which pre-trade guards a client may deliberately override, and the check
 * that decides whether a given rejection is being overridden.
 *
 * This file is the whole extension point for the app's "Trade Anyway"
 * button. Making a future guard overridable is three steps:
 *   1. add its code to OVERRIDABLE_GUARDS below,
 *   2. wrap that guard's rejection in `!isOverridden(code, payload.overrideGuard)`,
 *   3. add the code to deployStrategyX.schema.ts's `overrideGuard` enum.
 * The app needs no change -- it offers the button off the same list.
 *
 * The override is deliberately **scoped to one named guard** rather than a
 * blanket `force: true`. Overriding the trend guard must not also wave
 * through the drawdown, daily-loss, grid-risk, margin or slippage checks
 * that happen to run alongside it: those exist to stop an account being
 * blown up or margin-called, and there is no UI path to bypass them.
 */

/**
 * Judgement guards only -- "a range strategy is a poor fit while the market
 * trends" and "the quote I saw has moved" (SLIPPAGE_EXCEEDED: a price sanity
 * check on one order, not a limit on account risk) are calls the trader is
 * entitled to overrule. The override is per order and per guard.
 *
 * Capital-protection guards are deliberately absent and must stay that way:
 * DRAWDOWN_LIMIT_EXCEEDED, DAILY_LOSS_LIMIT_EXCEEDED, GRID_RISK_EXCEEDED,
 * MARGIN_REQUIREMENT_EXCEEDED, ZVWAP_CONSECUTIVE_LOSS_LIMIT.
 */
export const OVERRIDABLE_GUARDS: ReadonlySet<string> = new Set(["MARKET_REGIME_TRENDING", "SLIPPAGE_EXCEEDED"]);

/**
 * True only when the client explicitly named *this* guard AND this guard is
 * on the allow-list.
 *
 * Both halves matter. Requiring an exact code match means a client holding
 * an override for one guard can't ride it past a different guard that fires
 * on the same message. Re-checking the allow-list means an unrecognised or
 * capital-protection code is ignored rather than honoured, even if it slips
 * past schema validation (an older schema, a hand-rolled client).
 */
export function isOverridden(code: string, requested?: string): boolean {
  if (requested === undefined) return false;
  return requested === code && OVERRIDABLE_GUARDS.has(code);
}
