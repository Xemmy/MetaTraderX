import { config } from "../config";

export interface DrawdownCheckInput {
  /** Latest cached BASKET_STATUS.totalFloatingPnl for this account, if any has been seen yet. */
  floatingPnl?: number;
  /** Latest known ACCOUNT_INFO balance for this account, if any. */
  accountBalance?: number;
}

export interface DrawdownCheckResult {
  allowed: boolean;
  reason?: string;
}

/**
 * Maximum Drawdown & Position Limits (CLAUDE.md Phase 6): hard-blocks any
 * new EXECUTE_ORDER or DEPLOY_STRATEGY_X once an account's floating loss
 * exceeds a configurable percent of its balance -- independent of, and in
 * addition to, the per-order/per-grid risk guards. Only ever looks at
 * floating *losses*; a positive or unknown floatingPnl/accountBalance
 * always passes (fails open on missing data, same stance gridRiskGuard and
 * slippageGuard take).
 *
 * `config.risk.maxDrawdownPercent <= 0` disables the guard entirely (same
 * "0 = ignore" convention as maxDailyLossMoney), aligning this with the EA's
 * own equity kill-switch. Deliberately not exposed via overridableGuards.ts
 * -- disabling this guard is a config-level decision, not a per-request one.
 * The single exception is a FULL Max Lot ladder, waived per request in
 * maxLotLadderGuard.ts's isLadderDrawdownOverride and nowhere else.
 */
export function checkDrawdown({ floatingPnl, accountBalance }: DrawdownCheckInput): DrawdownCheckResult {
  if (config.risk.maxDrawdownPercent <= 0) {
    return { allowed: true };
  }
  if (floatingPnl === undefined || accountBalance === undefined || accountBalance <= 0 || floatingPnl >= 0) {
    return { allowed: true };
  }

  const drawdownPercent = (Math.abs(floatingPnl) / accountBalance) * 100;
  if (drawdownPercent > config.risk.maxDrawdownPercent) {
    return {
      allowed: false,
      reason: `Floating drawdown ${drawdownPercent.toFixed(2)}% exceeds the maximum allowed ${config.risk.maxDrawdownPercent}% of account balance`,
    };
  }
  return { allowed: true };
}
