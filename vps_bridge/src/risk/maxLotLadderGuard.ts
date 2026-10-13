/**
 * Pre-trade checks for DEPLOY_MAX_LOT_LADDER (schemas/deployMaxLotLadder.schema.ts).
 *
 * The ladder is sized app-side to lose exactly 50% or 100% of balance at its
 * stop, so the bridge's usual per-order risk ceilings would refuse every one
 * of them by design. What the bridge still checks is the thing the app can
 * get wrong from stale data: that the account has the free margin to carry
 * every order in the ladder.
 */

/** The ladder's own drawdown-override code -- the guard it names. */
export const LADDER_DRAWDOWN_OVERRIDE = "DRAWDOWN_LIMIT_EXCEEDED";

/**
 * Whether the drawdown guard is waived for this ladder.
 *
 * This is the one place a capital-protection guard can be overridden, and it
 * is kept out of overridableGuards.ts's OVERRIDABLE_GUARDS on purpose: adding
 * DRAWDOWN_LIMIT_EXCEEDED there would make it overridable for any message
 * type whose schema ever allowed it. Here the waiver needs all three of: this
 * message type (the caller only asks for DEPLOY_MAX_LOT_LADDER), the exact
 * code, and a FULL (riskPercent 100) ladder -- a trader who has chosen to
 * risk the whole balance has, by definition, accepted the drawdown the guard
 * exists to stop. A HALF ladder never waives it.
 */
export function isLadderDrawdownOverride(payload: { riskPercent?: number; overrideGuard?: string }): boolean {
  return payload.overrideGuard === LADDER_DRAWDOWN_OVERRIDE && payload.riskPercent === 100;
}

export interface LadderMarginCheckInput {
  symbol: string;
  levels: readonly number[];
  lotPerLevel: number;
  freeMargin?: number;
  leverage?: number;
  /** Cached ACCOUNT_INFO symbol block; only usable when it is this ladder's symbol. */
  symbolMeta?: { name?: string; contractSize: number };
}

export interface LadderMarginCheckResult {
  allowed: boolean;
  reason?: string;
  /** Estimated margin with every order filled, when it could be computed. */
  requiredMargin?: number;
}

/**
 * Rejects a ladder whose orders, all filled, would need more margin than the
 * account has free. 100%, not gridRiskGuard's 300% reserve: the app already
 * cut the ladder so every fill is affordable on the way to the stop, so this
 * is a stale-data backstop, not a sizing rule.
 *
 * Same estimate as checkGridMarginRequirement (lots * contractSize * price /
 * leverage), and the same fail-open stance whenever an input is unknown --
 * including a cached symbol block that belongs to a different symbol, whose
 * contract size would make the estimate meaningless. The EA re-checks with
 * OrderCalcMargin before placing anything.
 */
export function checkMaxLotLadderMargin({
  symbol,
  levels,
  lotPerLevel,
  freeMargin,
  leverage,
  symbolMeta,
}: LadderMarginCheckInput): LadderMarginCheckResult {
  if (
    freeMargin === undefined ||
    leverage === undefined ||
    leverage <= 0 ||
    symbolMeta === undefined ||
    symbolMeta.name === undefined ||
    symbolMeta.name.toUpperCase() !== symbol.toUpperCase() ||
    symbolMeta.contractSize <= 0
  ) {
    return { allowed: true };
  }

  let requiredMargin = 0;
  for (const price of levels) {
    requiredMargin += (lotPerLevel * symbolMeta.contractSize * price) / leverage;
  }
  if (requiredMargin > freeMargin + 1e-9) {
    return {
      allowed: false,
      requiredMargin,
      reason:
        `Ladder of ${levels.length} order(s) needs ~${requiredMargin.toFixed(2)} margin with every order filled, ` +
        `but only ${freeMargin.toFixed(2)} is free`,
    };
  }
  return { allowed: true, requiredMargin };
}
