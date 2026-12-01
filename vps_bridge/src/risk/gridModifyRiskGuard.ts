/**
 * Pre-trade guard for MODIFY_GRID, the counterpart to gridRiskGuard.ts's
 * checkGridRisk for DEPLOY_STRATEGY_X.
 *
 * A deploy is sized forward -- the EA derives each leg's lots from a risk
 * percent, so the risk is whatever was asked for. A modify is the opposite:
 * the lots already exist, and moving the shared outer stop re-prices what
 * they cost. That inversion is why this can't reuse checkGridRisk, which
 * takes a percent as input rather than deriving one from live legs.
 *
 * The point that makes this guard necessary at all: a grid's outer SL is
 * shared by every leg, so widening it raises the risk on legs that have
 * ALREADY FILLED, not just on the ones still resting. A five-leg grid with
 * two fills and three pendings has all five exposed to the new stop, and a
 * guard that looked only at the pending orders would wave through a change
 * that doubles the real exposure.
 */
import { config } from "../config";

/**
 * One leg of the grid being modified, open or resting.
 *
 * `entryPrice` is the cost basis the stop distance is measured from:
 * POSITION_PRICE_OPEN for a filled leg (where it actually opened) and
 * ORDER_PRICE_OPEN for a resting one (where it would). `volume` is the
 * post-modify volume -- the caller applies any MODIFY_GRID `legVolumes`
 * override before handing legs over, so this function never needs to know
 * that resizing happened.
 */
export interface GridLeg {
  kind: "OPEN" | "PENDING";
  entryPrice: number;
  volume: number;
}

export interface GridModifyRiskInput {
  legs: readonly GridLeg[];
  /**
   * The legs as they stand BEFORE this modify, for the "is this an
   * increase?" comparison. Defaults to `legs`. Needed once a modify can move
   * entry prices (MODIFY_GRID `legPrices`): comparing post-move legs against
   * themselves would always read as "no increase" and wave a re-spacing that
   * pushes legs further from the stop straight past the cap.
   */
  currentLegs?: readonly GridLeg[];
  /** The stop the legs currently carry, for the current-vs-projected comparison. Unknown/0 disables the "is this an increase?" test, which then fails safe by treating the change as an increase. */
  currentOuterSL?: number;
  /** The requested new shared stop. */
  newOuterSL: number;
  symbolMeta?: { tickValue: number; tickSize: number };
  /** Latest known ACCOUNT_INFO balance for this account, if any. */
  accountBalance?: number;
  /**
   * The ceiling for THIS grid when it is not the bridge-wide
   * config.risk.maxGridRiskPercent: a Half/Full grid (DEPLOY_STRATEGY_X.riskTier)
   * was deployed at 50/100% on purpose, so moving its stop is measured
   * against that. Never lowers the ceiling below the bridge-wide one.
   */
  maxPercentOverride?: number;
}

export interface GridModifyRiskResult {
  allowed: boolean;
  reason?: string;
  /** Present whenever the math could be done at all; absent when the guard failed open on missing inputs. */
  currentRiskUsd?: number;
  projectedRiskUsd?: number;
  projectedRiskPercent?: number;
}

/**
 * Rejects a MODIFY_GRID whose resulting total risk -- summed across the
 * grid's open AND pending legs against the requested new stop -- would
 * exceed config.risk.maxGridRiskPercent of balance.
 *
 *   riskUsd(leg)     = (|entryPrice - newOuterSL| / tickSize) * tickValue * volume
 *   projectedRiskUsd = sum over every leg, open and pending
 *
 * Same (distance / tickSize) * tickValue * volume conversion
 * analysis/symbolExposure.ts uses, so the number this guard rejects on and
 * the number the app's exposure pill displays can never disagree.
 *
 * Rejects only when the change also INCREASES risk. A grid can sit over the
 * cap through no action of the trader's -- balance drops, or the cap is
 * lowered -- and refusing to let them tighten the stop would trap them in
 * exactly the position this guard exists to prevent. So a risk-reducing
 * modify is always allowed through, however far over the cap the grid
 * currently is.
 *
 * Fails open whenever an input needed to compute an estimate isn't known
 * yet (no balance, no tick meta, no legs) -- the same stance checkGridRisk,
 * checkGridMarginRequirement, checkDrawdown and checkSlippage all take.
 */
export function checkGridModifyRisk({
  legs,
  currentLegs = legs,
  currentOuterSL,
  newOuterSL,
  symbolMeta,
  accountBalance,
  maxPercentOverride,
}: GridModifyRiskInput): GridModifyRiskResult {
  if (
    legs.length === 0 ||
    symbolMeta === undefined ||
    !(symbolMeta.tickSize > 0) ||
    !(symbolMeta.tickValue > 0) ||
    accountBalance === undefined ||
    !(accountBalance > 0) ||
    !(newOuterSL > 0)
  ) {
    return { allowed: true };
  }

  const projectedRiskUsd = sumLegRisk(legs, newOuterSL, symbolMeta);
  const projectedRiskPercent = (projectedRiskUsd / accountBalance) * 100;
  const maxPercent = Math.max(config.risk.maxGridRiskPercent, maxPercentOverride ?? 0);

  if (projectedRiskPercent <= maxPercent + 1e-9) {
    return { allowed: true, projectedRiskUsd, projectedRiskPercent };
  }

  // Over the cap. Only refuse if this change is what pushed it up -- an
  // unknown current stop counts as an increase, since there is no evidence
  // the trader is reducing anything.
  const currentRiskUsd =
    currentOuterSL !== undefined && currentOuterSL > 0
      ? sumLegRisk(currentLegs, currentOuterSL, symbolMeta)
      : undefined;

  if (currentRiskUsd !== undefined && projectedRiskUsd <= currentRiskUsd + 1e-9) {
    return { allowed: true, currentRiskUsd, projectedRiskUsd, projectedRiskPercent };
  }

  const openLegs = legs.filter((leg) => leg.kind === "OPEN").length;
  const pendingLegs = legs.length - openLegs;

  return {
    allowed: false,
    reason:
      `This change to the grid (stop ${newOuterSL}) would put ${projectedRiskPercent.toFixed(2)}% of the account ` +
      `at risk (${projectedRiskUsd.toFixed(2)} across ${openLegs} open and ${pendingLegs} pending leg(s)), ` +
      `above the maximum allowed ${maxPercent}%`,
    currentRiskUsd,
    projectedRiskUsd,
    projectedRiskPercent,
  };
}

function sumLegRisk(
  legs: readonly GridLeg[],
  outerSL: number,
  { tickValue, tickSize }: { tickValue: number; tickSize: number }
): number {
  let total = 0;
  for (const leg of legs) {
    if (!(leg.volume > 0) || !(leg.entryPrice > 0)) continue;
    const distance = Math.abs(leg.entryPrice - outerSL);
    total += (distance / tickSize) * tickValue * leg.volume;
  }
  return total;
}
