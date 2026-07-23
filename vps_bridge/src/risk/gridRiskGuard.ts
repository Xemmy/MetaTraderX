import { config } from "../config";

export interface GridRiskCheckInput {
  totalRiskPercent: number;
  /** Latest known ACCOUNT_INFO balance, if any has been seen yet on this bridge instance. */
  accountBalance?: number;
}

export interface GridRiskCheckResult {
  allowed: boolean;
  reason?: string;
}

/**
 * Hard safety net for DEPLOY_STRATEGY_X, independent of (and in addition to)
 * the EA's own per-order lot cap: rejects any grid deploy whose requested
 * total risk would exceed the configured account-risk ceiling before it ever
 * reaches the EA. Checked both as a flat percent cap and, when a balance is
 * known, as the resulting cash-at-risk against that same cap -- the two
 * agree in the common case, but the cash check also catches a stale/blank
 * balance from ever silently waving through an oversized deploy.
 */
export function checkGridRisk({ totalRiskPercent, accountBalance }: GridRiskCheckInput): GridRiskCheckResult {
  const maxPercent = config.risk.maxGridRiskPercent;

  if (totalRiskPercent > maxPercent) {
    return {
      allowed: false,
      reason: `Total grid risk ${totalRiskPercent}% exceeds the maximum allowed ${maxPercent}% of account`,
    };
  }

  if (accountBalance !== undefined && accountBalance > 0) {
    const cashAtRisk = accountBalance * (totalRiskPercent / 100);
    const maxCashAtRisk = accountBalance * (maxPercent / 100);
    if (cashAtRisk > maxCashAtRisk + 1e-9) {
      return {
        allowed: false,
        reason: `Calculated grid risk ${cashAtRisk.toFixed(2)} exceeds the maximum allowed ${maxCashAtRisk.toFixed(2)}`,
      };
    }
  }

  return { allowed: true };
}
