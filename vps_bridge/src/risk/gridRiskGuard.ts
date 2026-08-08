/**
 * Pre-trade guards for DEPLOY_STRATEGY_X. All of them run exactly once, when
 * the deploy payload arrives.
 *
 * That "once" is worth stating plainly now that Scalp Grid mode exists: a
 * deploy carrying `gridCycles > 1` re-enters the market up to that many times
 * (StrategyXGrid.mqh's GridProfitUpdate closes a cycle on its profit target or
 * give-back lock, then re-arms the grid), and none of those recycles come back
 * through the bridge. Nothing here sees them, so nothing here bounds them.
 *
 * What actually bounds a recycling grid is EA-local:
 *   - InpMaxGridCycles, a hard ceiling on total cycles that clamps whatever
 *     `gridCycles` asked for, independent of this payload;
 *   - the ADX re-check every recycle inherits by re-arming through
 *     ArmDormantGrid/DormantGridUpdate, which refuses to place legs into an
 *     active trend;
 *   - g_AutoStrategyActive, since a recycle activates on the same gated
 *     OnTick path as every other autonomous entry;
 *   - CheckEquityKillSwitch (BridgeEA.mq5), the 10% peak-equity floor that
 *     latches g_emergencyHalt and blocks all further entries.
 *
 * Deliberately NOT scaled here: multiplying `totalRiskPercent` by `gridCycles`
 * would be wrong. Each cycle runs flat-to-flat -- the grid is fully closed
 * before the next one arms -- so risk is not held concurrently across cycles
 * and a product would reject sound deploys.
 */
import { config } from "../config";

export interface GridRiskCheckInput {
  totalRiskPercent: number;
  /**
   * Latest known ACCOUNT_INFO balance, if any has been seen yet on this
   * bridge instance. Accepted but unused -- see checkGridRisk for why a
   * balance cannot tighten a percent-of-balance cap. Kept on the input so
   * call sites read uniformly alongside the guards that do need it, and so
   * a future cash-denominated rule here needs no call-site churn.
   */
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
 * reaches the EA.
 *
 * `accountBalance` is deliberately not consulted. It used to feed a second
 * "cash at risk vs. max cash at risk" comparison, but that check could never
 * fire: both sides are the same balance times a percent, so it reduces
 * algebraically to the percent comparison above and the balance cancels out.
 * Its doc comment claimed it caught a stale or blank balance, which it could
 * not do for exactly that reason. The real cash-denominated ceilings are
 * checkGridMarginRequirement (free-margin ratio) and checkDailyLossLimit
 * (money loss cap); this one is purely the percent cap it says it is.
 */
export function checkGridRisk({ totalRiskPercent }: GridRiskCheckInput): GridRiskCheckResult {
  const maxPercent = config.risk.maxGridRiskPercent;

  if (totalRiskPercent > maxPercent) {
    return {
      allowed: false,
      reason: `Total grid risk ${totalRiskPercent}% exceeds the maximum allowed ${maxPercent}% of account`,
    };
  }

  return { allowed: true };
}

/** Symbol contract specs needed to estimate margin -- mirrors the `symbol` block BridgeEA.mq5's BuildAccountInfoJson sends on ACCOUNT_INFO. */
export interface GridMarginSymbolMeta {
  tickValue: number;
  tickSize: number;
  contractSize: number;
}

export interface GridMarginCheckInput {
  rangeStart: number;
  rangeEnd: number;
  gridLevels: number;
  outerSL: number;
  totalRiskPercent: number;
  accountBalance?: number;
  /** Latest known ACCOUNT_INFO.marginFree for this account, if any. */
  freeMargin?: number;
  leverage?: number;
  symbolMeta?: GridMarginSymbolMeta;
}

/**
 * Phase RISK Node pre-validation: estimates the total margin every
 * proposed grid level would reserve and rejects the deploy if free margin
 * would leave less than `config.risk.minFreeMarginRatioPercent` of that
 * total in reserve ("Reject deployment payloads if Free Margin Ratio <
 * 300%").
 *
 * Mirrors the EA's own per-level equal-dollar-risk sizing exactly
 * (StrategyXGrid.mqh's HandleDeployStrategyX / BridgeEA.mq5's
 * CalculateLotSize): riskPerLevel = totalRiskPercent / gridLevels, lots =
 * (balance * riskPerLevel / 100) / ((slDistance / tickSize) * tickValue),
 * then converts each level's lots to a standard margin-required figure
 * (lots * contractSize * price / leverage) and sums across every level.
 * This is an estimate, not an exact replica: it doesn't apply the EA's own
 * InpMaxLotCap clamp or broker lot-step rounding, both of which only ever
 * shrink the EA's actual margin usage relative to this estimate -- so the
 * guard can reject a deploy the EA would have sized smaller, but never
 * lets one through that the EA would have sized larger.
 *
 * Fails open (same stance checkGridRisk/checkDrawdown/checkSlippage take)
 * whenever any input needed to compute an estimate isn't known yet.
 */
export function checkGridMarginRequirement({
  rangeStart,
  rangeEnd,
  gridLevels,
  outerSL,
  totalRiskPercent,
  accountBalance,
  freeMargin,
  leverage,
  symbolMeta,
}: GridMarginCheckInput): GridRiskCheckResult {
  if (
    accountBalance === undefined ||
    accountBalance <= 0 ||
    freeMargin === undefined ||
    leverage === undefined ||
    leverage <= 0 ||
    symbolMeta === undefined ||
    !Number.isFinite(gridLevels) ||
    gridLevels < 2
  ) {
    return { allowed: true };
  }

  const { tickValue, tickSize, contractSize } = symbolMeta;
  if (tickValue <= 0 || tickSize <= 0 || contractSize <= 0) {
    return { allowed: true };
  }

  const lo = Math.min(rangeStart, rangeEnd);
  const hi = Math.max(rangeStart, rangeEnd);
  const step = (hi - lo) / (gridLevels - 1);
  const riskMoneyPerLevel = accountBalance * (totalRiskPercent / gridLevels / 100);

  let totalMarginRequired = 0;
  for (let level = 0; level < gridLevels; level++) {
    const levelPrice = lo + step * level;
    const slDistance = Math.abs(levelPrice - outerSL);
    if (slDistance <= 0) continue; // outerSL coincides with this level -- EA skips it too, see StrategyXGrid.mqh
    const moneyPerLot = (slDistance / tickSize) * tickValue;
    if (moneyPerLot <= 0) continue;
    const lots = riskMoneyPerLevel / moneyPerLot;
    totalMarginRequired += (lots * contractSize * levelPrice) / leverage;
  }

  if (totalMarginRequired <= 0) {
    return { allowed: true };
  }

  const freeMarginRatioPercent = (freeMargin / totalMarginRequired) * 100;
  const minRatio = config.risk.minFreeMarginRatioPercent;
  if (freeMarginRatioPercent < minRatio - 1e-9) {
    return {
      allowed: false,
      reason:
        `Estimated Free Margin Ratio ${freeMarginRatioPercent.toFixed(1)}% (free margin ${freeMargin.toFixed(2)} vs. ` +
        `~${totalMarginRequired.toFixed(2)} required across ${gridLevels} level(s)) is below the minimum allowed ${minRatio}%`,
    };
  }
  return { allowed: true };
}

export interface MarketRegimeCheckInput {
  /** Latest known MARKET_REGIME.regime for this account, if any has been broadcast yet (see wsServer.ts's lastMarketRegimeByAccount). */
  regime?: "RANGING" | "TRENDING";
  /** Latest known MARKET_REGIME.adx, included only for the rejection message -- not itself compared against the threshold (the EA already applied it -- see MarketRegimeAnalyzer.mqh). */
  adx?: number;
  /** Requested grid boundaries, either order (min/max is taken internally, same as the EA's lo/hi in StrategyXGrid.mqh). */
  rangeStart?: number;
  rangeEnd?: number;
  /** Latest cached broker tick for this account/symbol, if any (see wsServer.ts's lastTickByAccount). */
  currentBid?: number;
  currentAsk?: number;
}

export interface MarketRegimeCheckResult extends GridRiskCheckResult {
  /**
   * Set only when allowed=true and the deploy was let through purely
   * because the requested range sits outside the current price while the
   * regime is TRENDING. The caller must pass this through to the EA
   * (DeployStrategyXPayload.is_dormant) so StrategyXGrid.mqh holds every
   * leg pending instead of submitting them immediately -- see that file's
   * OnTick dormant-grid handling.
   */
  isDormant?: boolean;
}

/**
 * Phase 13 Smart Market Regime Detection: blocks automated Strategy X Grid
 * deployment/expansion while the EA's most recently broadcast Market Regime
 * for this account is "Strong Trend" (mt5_ea/MarketRegimeAnalyzer.mqh's
 * ADX >= 25 + steep SMA slope classification) AND the requested grid range
 * overlaps the current price -- grids are a range-bound strategy, and
 * deploying one directly into an active trend fights that trend on every
 * leg on the wrong side of it. Independent of (and in addition to)
 * checkGridRisk/checkGridMarginRequirement above.
 *
 * A TRENDING regime no longer blocks a range that's still clear of price
 * (isOutside = currentBid > upperLimit || currentAsk < lowerLimit): that
 * deploy is let through as "Dormant / Pending" (isDormant: true) instead of
 * rejected outright, since it can't fight the trend until price actually
 * reaches it and the EA re-checks ADX at that point (see StrategyXGrid.mqh).
 *
 * Fails open (same stance every other guard here takes) when no regime has
 * been reported yet for this account, or the EA classified it Ranging.
 * Deliberately fails CLOSED (rejects, same as the pre-dormant version of
 * this guard did for every TRENDING deploy) when the regime is TRENDING but
 * the range/tick data needed to tell dormant apart from active isn't known
 * yet -- there's no safe default to let an unverifiable range through.
 */
export function checkMarketRegimeForGrid({
  regime,
  adx,
  rangeStart,
  rangeEnd,
  currentBid,
  currentAsk,
}: MarketRegimeCheckInput): MarketRegimeCheckResult {
  if (regime !== "TRENDING") {
    return { allowed: true };
  }

  const adxLabel = adx !== undefined ? adx.toFixed(1) : "?";

  if (rangeStart === undefined || rangeEnd === undefined || currentBid === undefined || currentAsk === undefined) {
    return {
      allowed: false,
      reason:
        `Market Regime is TRENDING (ADX ${adxLabel}) -- automated grid ` +
        `deployment/expansion is paused until the market returns to Ranging`,
    };
  }

  const lowerLimit = Math.min(rangeStart, rangeEnd);
  const upperLimit = Math.max(rangeStart, rangeEnd);
  const isOutside = currentBid > upperLimit || currentAsk < lowerLimit;

  if (!isOutside) {
    return {
      allowed: false,
      reason:
        `Market Regime is TRENDING (ADX ${adxLabel}) and the requested grid range [${lowerLimit}, ${upperLimit}] ` +
        `overlaps the current price (bid ${currentBid}, ask ${currentAsk}) -- automated grid deployment into an ` +
        `active trend is paused until the market returns to Ranging`,
    };
  }

  return { allowed: true, isDormant: true };
}

export interface DailyLossCheckInput {
  /** Sum of realized losses for this account over the trailing 24h (see DailyRealizedLossTracker), 0 if none. */
  realizedLossLast24h: number;
}

/**
 * Rolling 24-hour daily-loss cap (Phase RISK): hard-blocks any new
 * EXECUTE_ORDER/DEPLOY_STRATEGY_X once an account's realized loss over the
 * trailing 24 hours exceeds config.risk.maxDailyLossMoney. A zero/negative
 * ceiling disables the check entirely -- see config.ts's doc comment on
 * why a money ceiling has no universally sane always-on default.
 */
export function checkDailyLossLimit({ realizedLossLast24h }: DailyLossCheckInput): GridRiskCheckResult {
  const maxDailyLoss = config.risk.maxDailyLossMoney;
  if (maxDailyLoss <= 0) {
    return { allowed: true };
  }
  if (realizedLossLast24h > maxDailyLoss + 1e-9) {
    return {
      allowed: false,
      reason: `Realized loss over the trailing 24h (${realizedLossLast24h.toFixed(2)}) exceeds the maximum allowed daily loss ${maxDailyLoss.toFixed(2)}`,
    };
  }
  return { allowed: true };
}

/**
 * Tracks realized P&L per account_id in a rolling 24-hour window, purely
 * in-memory -- the bridge is not a durable trade-history store, so a
 * restart resets the window (fails open on a cold start, same stance every
 * other guard here takes on missing data). Fed from TRADE_UPDATE CLOSED
 * broadcasts by wsServer.ts's broadcast(), using the same
 * profit + commission + swap accounting BridgeEA.mq5's
 * ComputeBasketFloatingProfit/GlobalBreakevenManager use for "realized"
 * P&L on the EA side.
 */
export class DailyRealizedLossTracker {
  private static readonly windowMs = 24 * 60 * 60 * 1000;
  private readonly entriesByAccount = new Map<string, { lossAmount: number; atMs: number }[]>();

  /** Records one closed trade's net realized P&L; only losses (negative net) are ever tracked. */
  recordRealizedPnl(accountId: string, netProfit: number): void {
    if (netProfit >= 0) return;
    const entries = this.entriesByAccount.get(accountId) ?? [];
    entries.push({ lossAmount: -netProfit, atMs: Date.now() });
    this.entriesByAccount.set(accountId, entries);
  }

  /** Sum of realized losses in the trailing 24h for `accountId`, pruning anything older in the process. */
  getRealizedLossLast24h(accountId: string): number {
    const cutoff = Date.now() - DailyRealizedLossTracker.windowMs;
    const entries = (this.entriesByAccount.get(accountId) ?? []).filter((e) => e.atMs >= cutoff);
    this.entriesByAccount.set(accountId, entries);
    return entries.reduce((sum, e) => sum + e.lossAmount, 0);
  }
}
