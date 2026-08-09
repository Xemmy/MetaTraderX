/**
 * Regime gate for DEPLOY_STRATEGY_TREND -- the mirror image of
 * gridRiskGuard.ts's checkMarketRegimeForGrid.
 *
 * The grid guard blocks a mean-reversion deploy while the EA's most recent
 * MARKET_REGIME says TRENDING. This one blocks a breakout deploy while that
 * same broadcast says RANGING. Between them the two guards make it
 * structurally difficult to have the short-volatility and long-volatility
 * strategies both live on the same account in the same regime, which is the
 * configuration where their losses correlate instead of offsetting.
 *
 * WHY THIS IS ONLY A SOFT, ADVISORY-STRENGTH GATE
 *
 * The EA already applies the authoritative per-deploy gate: StrategyTrend.mqh
 * reads ADX from its OWN iADX handle on the DEPLOY'S symbol and timeframe and
 * refuses the entry below `minAdx`. That check is the one that matters,
 * because it measures the instrument actually being traded.
 *
 * The cached MARKET_REGIME this guard reads is not that. It is measured on
 * the EA's attached chart symbol at PERIOD_CURRENT (MarketRegimeAnalyzer.mqh
 * is Init'd with _Symbol), so for any deploy targeting a different symbol it
 * describes a different instrument. It is therefore used here only to reject
 * the clearly-contradictory case -- "you are arming a breakout strategy on
 * the same symbol the EA is currently calling range-bound" -- and it fails
 * open everywhere else:
 *
 *   - no regime cached yet for this account       -> allowed
 *   - regime is TRENDING                          -> allowed
 *   - regime is RANGING for a DIFFERENT symbol    -> allowed
 *   - regime is RANGING for THIS symbol           -> rejected
 *
 * That last case is the only one where the cached reading is known to
 * describe the instrument being deployed on. Failing open otherwise matches
 * the stance every other guard in this directory takes: a guard that cannot
 * verify its precondition must not manufacture a rejection.
 */
import type { GridRiskCheckResult } from "./gridRiskGuard";

export interface TrendRegimeCheckInput {
  /** Latest known MARKET_REGIME.regime for this account, if any has been broadcast yet (see wsServer.ts's lastMarketRegimeByAccount). */
  regime?: "RANGING" | "TRENDING";
  /** Latest known MARKET_REGIME.adx, included only for the rejection message. */
  adx?: number;
  /**
   * The symbol the cached MARKET_REGIME was measured on -- the EA's attached
   * chart symbol. Undefined when nothing has been broadcast yet.
   */
  regimeSymbol?: string;
  /** The symbol this deploy targets. */
  symbol: string;
}

/**
 * Rejects a breakout deploy only when the EA has just classified that exact
 * symbol as RANGING. See this file's header for why every other combination
 * is allowed through to the EA's own authoritative per-deploy ADX gate.
 */
export function checkMarketRegimeForTrend({
  regime,
  adx,
  regimeSymbol,
  symbol,
}: TrendRegimeCheckInput): GridRiskCheckResult {
  if (regime !== "RANGING") {
    return { allowed: true };
  }

  // Symbol comparison is case-insensitive and ignores broker suffixes on
  // neither side deliberately: `utils/symbolMapper.ts` owns suffix
  // normalization for symbols crossing the wire, and both of these values
  // originate from the EA itself (the MARKET_REGIME broadcast and the
  // deploy the app built from the EA's own symbol list), so they are
  // already in the same namespace. Only case is normalized, to survive a
  // client that upcased the symbol.
  if (regimeSymbol === undefined || regimeSymbol.toUpperCase() !== symbol.toUpperCase()) {
    return { allowed: true };
  }

  const adxLabel = adx !== undefined ? adx.toFixed(1) : "?";
  return {
    allowed: false,
    reason:
      `Market Regime for ${symbol} is RANGING (ADX ${adxLabel}) -- breakout deployment is paused until ` +
      `the market starts trending. A Donchian breakout entered in a range is the trade the range-bound ` +
      `strategies (Grid, Z VWAP, Envelopes) are designed to take the other side of`,
  };
}
