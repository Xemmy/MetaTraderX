import { describe, expect, it } from "vitest";
import { recommendStrategy } from "../src/analysis/strategyRecommender";
import { config } from "../src/config";
import type { MarketRegimePayload } from "../src/schemas/types";

/**
 * The Smart Strategy Recommendation Engine's whole contract is "given the
 * EA's latest reading, which strategy do we point the trader at". The
 * thresholds it compares against are pinned for the test run by
 * vitest.config.ts's `test.env` (ADX_TREND_THRESHOLD=25,
 * MAX_ACCOUNT_DRAWDOWN_PERCENT=10, MAX_GRID_RISK_PERCENT=10), so the
 * boundary assertions below don't drift with the runtime defaults.
 */
const NOW = 1_700_000_000_000;

function reading(overrides: Partial<MarketRegimePayload> = {}): MarketRegimePayload {
  return {
    symbol: "EURUSD",
    regime: "RANGING",
    adx: 12,
    atr: 0.0009,
    smaSlopePips: 1.2,
    timestamp: NOW - 30_000,
    ...overrides,
  };
}

describe("recommendStrategy fixtures", () => {
  it("uses the thresholds pinned by vitest.config.ts (sanity check on the fixture)", () => {
    expect(config.analysis.adxTrendThreshold).toBe(25);
    expect(config.risk.maxAccountDrawdownPercent).toBe(10);
    expect(config.risk.maxGridRiskPercent).toBe(10);
  });
});

describe("recommendStrategy regime classification", () => {
  it("recommends the grid in a low-ADX ranging market", () => {
    const result = recommendStrategy({ requestedSymbol: "EURUSD", regime: reading({ adx: 18 }), nowMs: NOW });

    expect(result.regime).toBe("RANGING");
    expect(result.recommended).toBe("STRATEGY_X_GRID");
    expect(result.adx_value).toBe(18);
    expect(result.message).toContain("Market is consolidating. Ideal for Grid deployment.");
  });

  it("recommends the pullback once ADX reaches the threshold", () => {
    const result = recommendStrategy({ requestedSymbol: "EURUSD", regime: reading({ adx: 25 }), nowMs: NOW });

    expect(result.regime).toBe("TRENDING");
    expect(result.recommended).toBe("STRATEGY_Y_PULLBACK");
    expect(result.message).toContain("Strong trend detected. Grid deployment is high risk.");
  });

  it("still recommends the grid a hair under the threshold (boundary is inclusive above only)", () => {
    const result = recommendStrategy({ requestedSymbol: "EURUSD", regime: reading({ adx: 24.99 }), nowMs: NOW });
    expect(result.recommended).toBe("STRATEGY_X_GRID");
  });

  it("defers to the EA's own TRENDING verdict even when raw ADX sits under the threshold", () => {
    // The EA also weighs SMA slope + higher-timeframe confirmation, and its
    // verdict is what checkMarketRegimeForGrid gates the actual deploy on
    // -- calling this one "ideal for Grid" would contradict a rejection the
    // bridge is about to issue.
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading({ adx: 22, regime: "TRENDING" }),
      nowMs: NOW,
    });

    expect(result.recommended).toBe("STRATEGY_Y_PULLBACK");
    expect(result.eaRegime).toBe("TRENDING");
  });

  it("warns off the grid on high ADX even when the EA still reads the market as ranging, and says which signal fired", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading({ adx: 31, regime: "RANGING" }),
      nowMs: NOW,
    });

    expect(result.recommended).toBe("STRATEGY_Y_PULLBACK");
    expect(result.eaRegime).toBe("RANGING");
    expect(result.message).toContain("the EA's own slope/higher-timeframe check still reads the market as ranging");
  });

  it("passes the EA's raw ATR/slope through for the app's Auto-Grid suggestion", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading({ atr: 0.00123, smaSlopePips: 4.5 }),
      nowMs: NOW,
    });

    expect(result.atr).toBe(0.00123);
    expect(result.smaSlopePips).toBe(4.5);
  });
});

describe("recommendStrategy with no usable reading", () => {
  it("recommends nothing at all before the EA's first broadcast", () => {
    const result = recommendStrategy({ requestedSymbol: "EURUSD", nowMs: NOW });

    expect(result.regime).toBe("UNKNOWN");
    expect(result.recommended).toBe("NONE");
    expect(result.adx_value).toBeNull();
    expect(result.asOfMs).toBeNull();
    expect(result.message).toMatch(/Waiting for the first market-regime reading/);
  });

  it("does not answer for one symbol with another symbol's reading", () => {
    const result = recommendStrategy({
      requestedSymbol: "XAUUSD",
      regime: reading({ symbol: "EURUSD", adx: 8 }),
      nowMs: NOW,
    });

    expect(result.regime).toBe("UNKNOWN");
    expect(result.recommended).toBe("NONE");
    expect(result.symbol).toBe("XAUUSD");
    expect(result.message).toContain("the EA is reporting on EURUSD");
  });

  it("matches symbols case-insensitively (the app may echo a differently-cased symbol back)", () => {
    const result = recommendStrategy({
      requestedSymbol: "eurusd",
      regime: reading({ symbol: "EURUSD", adx: 8 }),
      nowMs: NOW,
    });

    expect(result.recommended).toBe("STRATEGY_X_GRID");
    // Echoed back exactly as asked, not normalized.
    expect(result.symbol).toBe("eurusd");
  });
});

describe("recommendStrategy staleness", () => {
  it("does not flag a reading inside the freshness window", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading({ timestamp: NOW - 60_000 }),
      nowMs: NOW,
    });

    expect(result.stale).toBe(false);
    expect(result.ageMs).toBe(60_000);
  });

  it("flags a reading older than the window but still returns its verdict", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading({ adx: 8, timestamp: NOW - 20 * 60_000 }),
      nowMs: NOW,
    });

    expect(result.stale).toBe(true);
    expect(result.recommended).toBe("STRATEGY_X_GRID");
    expect(result.message).toContain("20m old");
  });

  it("clamps a future-stamped reading to age 0 rather than reporting a negative age", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading({ timestamp: NOW + 5_000 }),
      nowMs: NOW,
    });

    expect(result.ageMs).toBe(0);
    expect(result.stale).toBe(false);
  });
});

describe("recommendStrategy risk budget (10% hard account drawdown)", () => {
  it("reports full headroom on a clean account", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading(),
      accountBalance: 10_000,
      floatingPnl: 0,
      realizedLossLast24h: 0,
      nowMs: NOW,
    });

    expect(result.risk.maxAccountDrawdownPercent).toBe(10);
    expect(result.risk.usedDrawdownPercent).toBe(0);
    expect(result.risk.remainingDrawdownPercent).toBe(10);
    expect(result.risk.suggestedMaxRiskPercent).toBe(10);
  });

  it("counts floating and trailing-24h realized losses against the ceiling", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading(),
      accountBalance: 10_000,
      floatingPnl: -300,
      realizedLossLast24h: 200,
      nowMs: NOW,
    });

    expect(result.risk.usedDrawdownPercent).toBeCloseTo(5, 6);
    expect(result.risk.remainingDrawdownPercent).toBeCloseTo(5, 6);
    expect(result.risk.suggestedMaxRiskPercent).toBeCloseTo(5, 6);
    expect(result.message).toContain("5.0% of the 10% account limit remains");
  });

  it("ignores floating PROFIT rather than inflating the budget past the cap", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading(),
      accountBalance: 10_000,
      floatingPnl: 5_000,
      nowMs: NOW,
    });

    expect(result.risk.usedDrawdownPercent).toBe(0);
    expect(result.risk.remainingDrawdownPercent).toBe(10);
  });

  it("floors the remaining headroom at zero once the ceiling is blown through", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading(),
      accountBalance: 10_000,
      floatingPnl: -2_500,
      nowMs: NOW,
    });

    expect(result.risk.usedDrawdownPercent).toBeCloseTo(25, 6);
    expect(result.risk.remainingDrawdownPercent).toBe(0);
    expect(result.risk.suggestedMaxRiskPercent).toBe(0);
  });

  it("falls back to the configured caps when no balance has been cached yet", () => {
    const result = recommendStrategy({ requestedSymbol: "EURUSD", regime: reading(), nowMs: NOW });

    expect(result.risk.usedDrawdownPercent).toBeNull();
    expect(result.risk.remainingDrawdownPercent).toBeNull();
    expect(result.risk.suggestedMaxRiskPercent).toBe(10);
  });
});

describe("recommendStrategy risk budget -- maxAccountDrawdownPercentOverride (the EA's live kill-switch ceiling)", () => {
  it("uses the override in place of the static config default when the trader has changed the EA's live ceiling", () => {
    // config.risk.maxAccountDrawdownPercent is pinned to 10 for this whole
    // file; a trader who armed a tighter 5% ceiling from Settings -> EA
    // Tuning -> Kill Switch should see THAT number everywhere, not the
    // bridge's static config.
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading(),
      accountBalance: 10_000,
      floatingPnl: -300,
      maxAccountDrawdownPercentOverride: 5,
      nowMs: NOW,
    });

    expect(result.risk.maxAccountDrawdownPercent).toBe(5);
    expect(result.risk.usedDrawdownPercent).toBeCloseTo(3, 6);
    expect(result.risk.remainingDrawdownPercent).toBeCloseTo(2, 6);
    expect(result.message).toContain("2.0% of the 5% account limit remains");
  });

  it("falls back to the config default when no EA_CONFIG has been cached for this account yet", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading(),
      accountBalance: 10_000,
      maxAccountDrawdownPercentOverride: undefined,
      nowMs: NOW,
    });

    expect(result.risk.maxAccountDrawdownPercent).toBe(10);
  });

  it.each([-5, NaN, Infinity, -Infinity])(
    "ignores a non-sane override (%s) and falls back to the config default, same fail-open stance as the rest of this file",
    (bad) => {
      const result = recommendStrategy({
        requestedSymbol: "EURUSD",
        regime: reading(),
        accountBalance: 10_000,
        maxAccountDrawdownPercentOverride: bad,
        nowMs: NOW,
      });

      expect(result.risk.maxAccountDrawdownPercent).toBe(10);
      expect(result.risk.drawdownGuardDisabled).toBe(false);
      // The default is advisory only -- it must be flagged as not the EA's real limit.
      expect(result.risk.ceilingKnown).toBe(false);
    }
  );

  it("flags the ceiling as known only when the EA reported one", () => {
    const known = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading(),
      accountBalance: 10_000,
      maxAccountDrawdownPercentOverride: 4,
      nowMs: NOW,
    });
    expect(known.risk.ceilingKnown).toBe(true);
    expect(known.risk.maxAccountDrawdownPercent).toBe(4);
    expect(known.risk.remainingDrawdownPercent).not.toBeNull();
  });

  it("honours a 0 override as a REAL disabled state, never discarding it for the config default", () => {
    // The "0 = ignore" landmine: 0 used to be treated as "not sane" and
    // silently replaced with the config default, so the app would display
    // "10% max drawdown" while the EA enforced nothing. 0 must now be
    // reported honestly as disabled.
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      regime: reading(),
      accountBalance: 10_000,
      floatingPnl: -300,
      realizedLossLast24h: 200,
      maxAccountDrawdownPercentOverride: 0,
      nowMs: NOW,
    });

    expect(result.risk.maxAccountDrawdownPercent).toBe(0);
    expect(result.risk.drawdownGuardDisabled).toBe(true);
    expect(result.risk.usedDrawdownPercent).toBeNull();
    expect(result.risk.remainingDrawdownPercent).toBeNull();
    // Uncapped by drawdown, still floored by the bridge's own grid-risk cap.
    expect(result.risk.suggestedMaxRiskPercent).toBe(config.risk.maxGridRiskPercent);
  });

  it("still reports a budget when there is no reading to recommend from", () => {
    const result = recommendStrategy({
      requestedSymbol: "EURUSD",
      accountBalance: 10_000,
      floatingPnl: -100,
      nowMs: NOW,
    });

    expect(result.recommended).toBe("NONE");
    expect(result.risk.remainingDrawdownPercent).toBeCloseTo(9, 6);
  });
});
