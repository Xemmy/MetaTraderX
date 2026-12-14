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
import type { MarketRegimePayload } from "../schemas/types";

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
  /**
   * DEPLOY_STRATEGY_X.riskTier. A tiered grid has already been bounded to
   * exactly 50% or 100% by checkGridRiskTier, a size the trader chose on
   * purpose, so the account-risk ceiling below does not apply to it (the
   * same stance maxLotLadderGuard.ts takes for Max Lot ladders).
   */
  riskTier?: GridRiskTier;
}

export type GridRiskTier = "HALF" | "FULL";

/** Percent of balance each tier stands for -- the only two values a tiered grid may carry. */
export const GRID_RISK_TIER_PERCENT: Readonly<Record<GridRiskTier, number>> = { HALF: 50, FULL: 100 };

/** Ceiling for an untiered grid: the schema's maximum before tiers existed, mirrored by the EA. */
export const GRID_UNTIERED_MAX_RISK_PERCENT = 20;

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
export function checkGridRisk({ totalRiskPercent, riskTier }: GridRiskCheckInput): GridRiskCheckResult {
  if (riskTier !== undefined) {
    return { allowed: true };
  }
  const maxPercent = config.risk.maxGridRiskPercent;

  if (totalRiskPercent > maxPercent) {
    return {
      allowed: false,
      reason: `Total grid risk ${totalRiskPercent}% exceeds the maximum allowed ${maxPercent}% of account`,
    };
  }

  return { allowed: true };
}

export interface GridRiskTierResult extends GridRiskCheckResult {
  /** The ERROR code to refuse with: a field conflict is INVALID_PAYLOAD, a risk size is GRID_RISK_EXCEEDED. */
  code?: "INVALID_PAYLOAD" | "GRID_RISK_EXCEEDED";
}

export interface GridRiskTierInput {
  totalRiskPercent: number;
  riskTier?: GridRiskTier;
  lotPerLevel?: number;
  lotWeights?: readonly number[];
  gridCycles?: number;
}

/**
 * The field pairings deployStrategyX.schema.ts can't express, checked before
 * any other grid guard. The EA repeats every one of them (StrategyXGrid.mqh's
 * HandleDeployStrategyX), so a bypassed or outdated bridge still can't place
 * an unpaired grid.
 *
 *   - Over 20% needs a tier, and a tier needs exactly its own percent: a
 *     stray 70, or a HALF grid sent at 100, is refused rather than guessed.
 *   - A tier needs `lotPerLevel`: the app sized that grid leg by leg and
 *     showed the trader the loss at the stop, which is what the tier confirms.
 *   - A tier can't recycle (`gridCycles` > 1): each recycle would re-risk the
 *     whole tier with no confirmation in between.
 *   - `lotPerLevel` and `lotWeights` both decide each leg's lots, so a grid
 *     carrying both has no single meaning.
 */
export function checkGridRiskTier({
  totalRiskPercent,
  riskTier,
  lotPerLevel,
  lotWeights,
  gridCycles,
}: GridRiskTierInput): GridRiskTierResult {
  if (lotPerLevel !== undefined && lotWeights !== undefined) {
    return { allowed: false, code: "INVALID_PAYLOAD", reason: "A grid can use a fixed lot per order or a lot split, not both" };
  }
  if (riskTier === undefined) {
    if (totalRiskPercent > GRID_UNTIERED_MAX_RISK_PERCENT) {
      return {
        allowed: false,
        code: "GRID_RISK_EXCEEDED",
        reason: `Total grid risk ${totalRiskPercent}% is above ${GRID_UNTIERED_MAX_RISK_PERCENT}%: only a fixed-lot Half (50%) or Full (100%) grid may go higher`,
      };
    }
    return { allowed: true };
  }
  const tierPercent = GRID_RISK_TIER_PERCENT[riskTier];
  if (tierPercent === undefined || totalRiskPercent !== tierPercent) {
    return {
      allowed: false,
      code: "GRID_RISK_EXCEEDED",
      reason: `A ${riskTier} grid must risk exactly ${tierPercent}% of balance, not ${totalRiskPercent}%`,
    };
  }
  if (lotPerLevel === undefined) {
    return { allowed: false, code: "INVALID_PAYLOAD", reason: `A ${riskTier} grid needs a fixed lot per order` };
  }
  if (gridCycles !== undefined && gridCycles > 1) {
    return { allowed: false, code: "INVALID_PAYLOAD", reason: `A ${riskTier} grid can't recycle: set cycles to 1` };
  }
  return { allowed: true };
}

/**
 * Entry price of every level, ascending from the range's low edge -- the same
 * `lo + step * level` StrategyXGrid.mqh's PlaceGridLevels walks.
 */
export function gridLevelPrices(rangeStart: number, rangeEnd: number, gridLevels: number): number[] {
  const lo = Math.min(rangeStart, rangeEnd);
  const hi = Math.max(rangeStart, rangeEnd);
  if (!Number.isFinite(gridLevels) || gridLevels < 2) return [];
  const step = (hi - lo) / (gridLevels - 1);
  const prices: number[] = [];
  for (let level = 0; level < gridLevels; level++) prices.push(lo + step * level);
  return prices;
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
  /** Needed only with `lotWeights`, to know which edge of the range is nearest market. */
  direction?: "BUY" | "SELL";
  /** DEPLOY_STRATEGY_X.lotWeights -- see gridLevelRiskShares below. */
  lotWeights?: number[];
  /** DEPLOY_STRATEGY_X.lotPerLevel: every level carries exactly this lot, so the estimate needs no risk split. */
  lotPerLevel?: number;
}

/**
 * How much of `totalRiskMoney` each level carries, given the per-level
 * money-at-risk-per-lot figures. Mirrors StrategyXGrid.mqh's PlaceGridLevels:
 *
 *   - no weights: equal RISK per level (the historical split);
 *   - weights: lots_i = K * w_i with K chosen so sum(lots_i * moneyPerLot_i)
 *     equals totalRiskMoney, i.e. the same total budget re-shaped by lot
 *     share. `weightsByLevel` is already mapped from the wire's
 *     nearest-market-first order onto ascending level index.
 *
 * Returns lots per level (0 for a level the EA would skip), or undefined
 * when the weights can't be applied (so callers fall back to failing open).
 */
export function gridLevelLots(
  moneyPerLotByLevel: number[],
  totalRiskMoney: number,
  weightsByLevel?: number[]
): number[] | undefined {
  const n = moneyPerLotByLevel.length;
  if (!weightsByLevel) {
    const riskPerLevel = totalRiskMoney / n;
    return moneyPerLotByLevel.map((m) => (m > 0 ? riskPerLevel / m : 0));
  }
  if (weightsByLevel.length !== n) return undefined;
  let weightedMoney = 0;
  for (let i = 0; i < n; i++) {
    if (moneyPerLotByLevel[i] > 0) weightedMoney += weightsByLevel[i] * moneyPerLotByLevel[i];
  }
  if (weightedMoney <= 0) return undefined;
  const k = totalRiskMoney / weightedMoney;
  return moneyPerLotByLevel.map((m, i) => (m > 0 ? k * weightsByLevel[i] : 0));
}

/**
 * Maps DEPLOY_STRATEGY_X.lotWeights (index 0 = the level nearest market)
 * onto ascending level index (level 0 = the range's LOW edge), the order
 * the EA and every loop here walk the ladder in. A BUY grid's nearest level
 * is the top of its range, so its weights are reversed; a SELL grid's is
 * the bottom, so they already line up.
 */
export function lotWeightsByLevel(lotWeights: number[], direction: "BUY" | "SELL"): number[] {
  return direction === "BUY" ? [...lotWeights].reverse() : [...lotWeights];
}

/**
 * Phase RISK Node pre-validation: estimates the total margin every
 * proposed grid level would reserve and rejects the deploy if free margin
 * would leave less than `config.risk.minFreeMarginRatioPercent` of that
 * total in reserve ("Reject deployment payloads if Free Margin Ratio <
 * 300%").
 *
 * Mirrors the EA's own per-level sizing (StrategyXGrid.mqh's
 * PlaceGridLevels, via gridLevelLots above): equal dollar risk per level by
 * default, or the trader's `lotWeights` split scaled to the same total
 * budget, then converts each level's lots to a standard margin-required figure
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
  direction,
  lotWeights,
  lotPerLevel,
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
  const totalRiskMoney = accountBalance * (totalRiskPercent / 100);

  const levelPrices: number[] = [];
  const moneyPerLotByLevel: number[] = [];
  for (let level = 0; level < gridLevels; level++) {
    const levelPrice = lo + step * level;
    levelPrices.push(levelPrice);
    // outerSL coinciding with a level gives 0 here -- the EA skips that
    // level too, see StrategyXGrid.mqh.
    moneyPerLotByLevel.push((Math.abs(levelPrice - outerSL) / tickSize) * tickValue);
  }

  // A weighted split without a direction can't be placed on the ladder;
  // fall back to the equal-risk estimate rather than guessing.
  const weights =
    lotWeights && direction ? lotWeightsByLevel(lotWeights, direction) : undefined;
  const lotsByLevel =
    lotPerLevel !== undefined && lotPerLevel > 0
      ? moneyPerLotByLevel.map(() => lotPerLevel)
      : gridLevelLots(moneyPerLotByLevel, totalRiskMoney, weights);
  if (!lotsByLevel) {
    return { allowed: true };
  }

  let totalMarginRequired = 0;
  for (let level = 0; level < gridLevels; level++) {
    totalMarginRequired += (lotsByLevel[level] * contractSize * levelPrices[level]) / leverage;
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
  regime?: MarketRegimePayload["regime"];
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
/**
 * The regime reading, but only when it was computed for `symbol`. The EA
 * analyses its own chart symbol, so a terminal whose chart is another
 * instrument must not have that instrument's ADX applied to this grid.
 * Returns undefined (treated as "no reading", i.e. not TRENDING) otherwise.
 * An empty/absent regime symbol is treated as unknown and also ignored.
 */
export function regimeIfForSymbol<T extends { symbol?: string }>(regime: T | undefined, symbol: string): T | undefined {
  if (!regime || typeof regime.symbol !== "string") return undefined;
  return regime.symbol.toUpperCase() === symbol.toUpperCase() ? regime : undefined;
}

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
 * Tracks realized P&L per account_id in a rolling 24-hour window, in
 * memory, seeded per account from the trade journal on first use so a
 * restart does not reset the window (a missing journal fails open, same
 * stance every other guard here takes on missing data). Fed from TRADE_UPDATE CLOSED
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

  /**
   * Loads past losses (from the durable trade journal) so a bridge restart
   * does not reset the day's loss. Callers seed an account once, before
   * recording any live close for it.
   */
  seed(accountId: string, losses: { lossAmount: number; atMs: number }[]): void {
    const entries = this.entriesByAccount.get(accountId) ?? [];
    for (const l of losses) if (l.lossAmount > 0) entries.push(l);
    this.entriesByAccount.set(accountId, entries);
  }

  /** Sum of realized losses in the trailing 24h for `accountId`, pruning anything older in the process. */
  getRealizedLossLast24h(accountId: string): number {
    const cutoff = Date.now() - DailyRealizedLossTracker.windowMs;
    const entries = (this.entriesByAccount.get(accountId) ?? []).filter((e) => e.atMs >= cutoff);
    this.entriesByAccount.set(accountId, entries);
    return entries.reduce((sum, e) => sum + e.lossAmount, 0);
  }

  /**
   * RESET_DAILY_LOSS_LIMIT: forgets every tracked loss for this account, so
   * checkDailyLossLimit sees a clean trailing 24h on the very next order.
   * Deliberately per-account -- clearing one trader's own ledger must never
   * touch another account's. The seeded-from-journal flag
   * (wsServer.ts's dailyLossSeeded) is left alone: the journal itself is
   * historical record and is not rewritten, only the in-memory guard tally.
   */
  clear(accountId: string): void {
    this.entriesByAccount.delete(accountId);
  }
}
