import { config } from "../config";
import type { MarketRegimePayload, RegimeSnapshotPayload, RegimeSnapshotRiskBudget } from "../schemas/types";

export interface StrategyRecommendationInput {
  /** Symbol the app asked about, echoed back on the reply unchanged. */
  requestedSymbol: string;
  /** Latest cached MARKET_REGIME for the requesting account, if the EA has broadcast one yet (wsServer.ts's lastMarketRegimeByAccount). */
  regime?: MarketRegimePayload;
  /** Latest cached ACCOUNT_INFO balance for the account, if known -- only used to size the advisory risk budget. */
  accountBalance?: number;
  /** Latest cached BASKET_STATUS.totalFloatingPnl for the account, if known (negative = floating loss). */
  floatingPnl?: number;
  /** Trailing-24h realized loss for the account as a positive number, 0 if none (DailyRealizedLossTracker). */
  realizedLossLast24h?: number;
  /**
   * The EA's own LIVE equity kill-switch ceiling for this account, if known --
   * wsServer.ts's lastEaConfigByAccount, i.e. the most recent EA_CONFIG's
   * `killSwitch.effective.maxDrawdownPercent`. This is the number that
   * actually trips the kill-switch, and can differ from
   * `config.risk.maxAccountDrawdownPercent` the instant a trader changes it
   * via Settings -> EA Tuning -> Kill Switch (SET_EA_CONFIG), since that
   * write only ever reaches the EA -- nothing on the bridge used to consult
   * it. When present and sane (a finite number >= 0), this OVERRIDES the
   * static config default so the advisory risk budget stays in step with
   * what will actually trip; undefined (no EA_CONFIG cached yet for this
   * account) falls back to the config default exactly as before. `0` is a
   * real value here, not "unset" -- it means the trader has disabled the
   * kill-switch, and computeRiskBudget reports that explicitly rather than
   * substituting the config default.
   */
  maxAccountDrawdownPercentOverride?: number;
  /** Injectable clock, for deterministic staleness assertions in tests. */
  nowMs?: number;
}

const RANGING_MESSAGE = "Market is consolidating. Ideal for Grid deployment.";
const TRENDING_MESSAGE =
  "Strong trend detected. Grid deployment is high risk. Recommend Pullback strategy.";

/**
 * Smart Strategy Recommendation Engine: turns the EA's most recent Market
 * Regime reading into a pre-trade "deploy Strategy X (Grid) or Strategy Y
 * (Pullback)?" verdict for the app's RecommendationCard.
 *
 * The rule is the ADX threshold one:
 *   adx <  config.analysis.adxTrendThreshold -> RANGING  -> STRATEGY_X_GRID
 *   adx >= config.analysis.adxTrendThreshold -> TRENDING -> STRATEGY_Y_PULLBACK
 *
 * with one deliberate tightening: the EA's OWN verdict can also force
 * TRENDING. The EA classifies on ADX *and* SMA slope *and* higher-timeframe
 * confirmation (mt5_ea/MarketRegimeAnalyzer.mqh), so the two can disagree in
 * both directions -- and only one of those directions is safe to ignore.
 * When ADX alone says trending but the EA said RANGING, warning the trader
 * off a grid costs them a deploy the bridge would have allowed. When the EA
 * says TRENDING but ADX sits a hair under the threshold, telling them a grid
 * is "ideal" would contradict checkMarketRegimeForGrid, which is about to
 * reject that very deploy (or hold it dormant). So: recommend the grid only
 * when both agree it's ranging.
 *
 * Advisory only. Nothing here gates or sizes an actual order -- the hard
 * limits stay where they already are (the EA's lot cap and equity
 * kill-switch, and risk/gridRiskGuard.ts on the bridge). A trader who wants
 * a grid in a trending market can still deploy one; the app just makes them
 * override the warning first, and the bridge's own guard still decides
 * whether that deploy runs live or sits dormant outside price.
 *
 * Fails silent rather than guessing: with no cached reading for this
 * account the verdict is UNKNOWN/NONE and the message says the EA hasn't
 * reported yet, instead of defaulting to either strategy.
 */
export function recommendStrategy({
  requestedSymbol,
  regime,
  accountBalance,
  floatingPnl,
  realizedLossLast24h,
  maxAccountDrawdownPercentOverride,
  nowMs = Date.now(),
}: StrategyRecommendationInput): RegimeSnapshotPayload {
  const risk = computeRiskBudget({
    accountBalance,
    floatingPnl,
    realizedLossLast24h,
    maxAccountDrawdownPercentOverride,
  });

  // The EA only ever reports on its own attached chart symbol, so a request
  // for anything else legitimately has no data -- treat it exactly like
  // "nothing broadcast yet" rather than answering with another symbol's ADX.
  if (!regime || !symbolsMatch(regime.symbol, requestedSymbol)) {
    return {
      symbol: requestedSymbol,
      regime: "UNKNOWN",
      recommended: "NONE",
      adx_value: null,
      message: regime
        ? `No market data for ${requestedSymbol} yet -- the EA is reporting on ${regime.symbol}. ` +
          "Attach it to a chart for this symbol to get a recommendation."
        : "Waiting for the first market-regime reading from MT5 -- no recommendation yet.",
      eaRegime: null,
      atr: null,
      smaSlopePips: null,
      asOfMs: null,
      ageMs: null,
      stale: false,
      risk,
    };
  }

  const ageMs = Math.max(0, nowMs - regime.timestamp);
  const stale = ageMs > config.analysis.regimeStaleAfterMs;
  const trending = regime.adx >= config.analysis.adxTrendThreshold || regime.regime === "TRENDING";

  return {
    symbol: requestedSymbol,
    regime: trending ? "TRENDING" : "RANGING",
    recommended: trending ? "STRATEGY_Y_PULLBACK" : "STRATEGY_X_GRID",
    adx_value: regime.adx,
    message: buildMessage({ trending, regime, stale, ageMs, risk }),
    eaRegime: regime.regime,
    atr: regime.atr,
    smaSlopePips: regime.smaSlopePips,
    asOfMs: regime.timestamp,
    ageMs,
    stale,
    risk,
  };
}

/**
 * The two headline sentences are the ones the feature spec fixes verbatim;
 * everything appended after them is context the trader can act on -- a
 * staleness caveat when the EA link has gone quiet, and the drawdown
 * headroom left under the hard account ceiling, so the risk figure they see
 * before deploying is the same one the guards will measure them against.
 */
function buildMessage({
  trending,
  regime,
  stale,
  ageMs,
  risk,
}: {
  trending: boolean;
  regime: MarketRegimePayload;
  stale: boolean;
  ageMs: number;
  risk: RegimeSnapshotRiskBudget;
}): string {
  const parts = [trending ? TRENDING_MESSAGE : RANGING_MESSAGE];

  // Worth calling out explicitly: the headline says "trend" but the EA,
  // which also weighs slope and the higher timeframe, disagreed. The
  // warning still stands (see recommendStrategy), the trader just deserves
  // to know which of the two signals produced it.
  if (trending && regime.regime === "RANGING") {
    parts.push(
      `ADX ${regime.adx.toFixed(1)} is at or above the ${config.analysis.adxTrendThreshold} trend threshold, ` +
        "though the EA's own slope/higher-timeframe check still reads the market as ranging."
    );
  }

  if (stale) {
    parts.push(`Reading is ${formatAge(ageMs)} old -- check that MT5 is still connected before acting on it.`);
  }

  if (risk.remainingDrawdownPercent !== null) {
    parts.push(
      `Drawdown headroom: ${risk.remainingDrawdownPercent.toFixed(1)}% of the ` +
        `${risk.maxAccountDrawdownPercent}% account limit remains -- keep this deploy at or under ` +
        `${risk.suggestedMaxRiskPercent.toFixed(1)}% total risk.`
    );
  } else {
    parts.push(`Keep this deploy at or under ${risk.suggestedMaxRiskPercent.toFixed(1)}% total risk.`);
  }

  return parts.join(" ");
}

/**
 * How much of the hard account drawdown ceiling is still available, and the
 * total risk percent a new deploy should therefore stay under.
 *
 * "Used" is floating loss plus trailing-24h realized loss, both as a
 * percent of balance. That's deliberately not the same quantity the EA's
 * kill-switch latches on (equity below peak equity) -- the bridge doesn't
 * track peak equity, and inventing one from the balances it happens to
 * have cached would produce a number that drifts from the EA's. This is an
 * advisory floor instead: it can only ever suggest a SMALLER budget than
 * the raw cap, never a larger one, so it stays conservative when the two
 * views of "drawdown" diverge.
 *
 * Fails open on unknown/zero balance (same stance every guard in
 * risk/gridRiskGuard.ts takes): the suggestion falls back to the smaller of
 * the two configured ceilings rather than blocking the trader on missing
 * ACCOUNT_INFO.
 *
 * The ceiling itself prefers `maxAccountDrawdownPercentOverride` -- the EA's
 * own live kill-switch value -- over the static `config.risk` default when
 * the caller has one (see StrategyRecommendationInput's doc comment on that
 * field for why). Anything not a sane non-negative number is ignored and
 * falls back to the config default, the same fail-open stance as the rest of
 * this function.
 *
 * A `0` override is honoured as a *real* value meaning "kill-switch
 * disabled", never discarded in favour of the config default -- doing so
 * used to make the app report a ceiling the EA was not enforcing. Disabled
 * is represented as `drawdownGuardDisabled: true` plus a null
 * `remainingDrawdownPercent`/`usedDrawdownPercent`, never as a `0` ceiling
 * that would otherwise floor every suggested size to 0.
 */
function computeRiskBudget({
  accountBalance,
  floatingPnl,
  realizedLossLast24h,
  maxAccountDrawdownPercentOverride,
}: Pick<
  StrategyRecommendationInput,
  "accountBalance" | "floatingPnl" | "realizedLossLast24h" | "maxAccountDrawdownPercentOverride"
>): RegimeSnapshotRiskBudget {
  const rawOverride =
    maxAccountDrawdownPercentOverride !== undefined && Number.isFinite(maxAccountDrawdownPercentOverride)
      ? maxAccountDrawdownPercentOverride
      : undefined;
  const drawdownGuardDisabled = rawOverride === 0;
  // False when the EA has not reported its live kill-switch ceiling (no
  // EA_CONFIG cached: terminal offline/just reconnected). The ceiling below
  // is then only the static bridge default, NOT what the EA enforces, so it
  // must not be presented as the account's limit -- a 4% prop-firm account
  // would read as 80%. Consumers ignore the figures when this is false.
  const ceilingKnown = rawOverride !== undefined && rawOverride >= 0;
  const maxAccountDrawdownPercent =
    rawOverride !== undefined && rawOverride >= 0 ? rawOverride : config.risk.maxAccountDrawdownPercent;
  const gridCap = config.risk.maxGridRiskPercent;

  if (drawdownGuardDisabled) {
    return {
      maxAccountDrawdownPercent,
      usedDrawdownPercent: null,
      remainingDrawdownPercent: null,
      suggestedMaxRiskPercent: gridCap,
      drawdownGuardDisabled: true,
      ceilingKnown: true,
    };
  }

  if (accountBalance === undefined || !Number.isFinite(accountBalance) || accountBalance <= 0) {
    return {
      maxAccountDrawdownPercent,
      usedDrawdownPercent: null,
      remainingDrawdownPercent: null,
      suggestedMaxRiskPercent: Math.min(gridCap, maxAccountDrawdownPercent),
      drawdownGuardDisabled: false,
      ceilingKnown,
    };
  }

  const floatingLoss = Math.max(0, -(floatingPnl ?? 0));
  const realizedLoss = Math.max(0, realizedLossLast24h ?? 0);
  const usedDrawdownPercent = ((floatingLoss + realizedLoss) / accountBalance) * 100;
  const remainingDrawdownPercent = Math.max(0, maxAccountDrawdownPercent - usedDrawdownPercent);

  return {
    maxAccountDrawdownPercent,
    usedDrawdownPercent,
    remainingDrawdownPercent,
    suggestedMaxRiskPercent: Math.min(gridCap, remainingDrawdownPercent),
    drawdownGuardDisabled: false,
    ceilingKnown,
  };
}

/**
 * Case-insensitive on purpose, unlike the symbol strings the bridge
 * forwards to the EA: this only decides whether a cached reading describes
 * the symbol being asked about, and never reaches SymbolSelect, so matching
 * "eurusd" to the EA's "EURUSD" is safe here even though normalizing case
 * on an outbound order would not be.
 */
function symbolsMatch(a: string, b: string): boolean {
  return a.trim().toUpperCase() === b.trim().toUpperCase();
}

function formatAge(ageMs: number): string {
  const minutes = Math.floor(ageMs / 60_000);
  if (minutes < 1) return `${Math.floor(ageMs / 1000)}s`;
  if (minutes < 60) return `${minutes}m`;
  return `${Math.floor(minutes / 60)}h${minutes % 60}m`;
}
