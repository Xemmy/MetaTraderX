import { describe, expect, it } from "vitest";
import { checkMarketRegimeForTrend } from "../src/risk/trendRiskGuard";
import { checkMarketRegimeForGrid } from "../src/risk/gridRiskGuard";

/**
 * Regime gate for DEPLOY_STRATEGY_TREND -- the mirror of
 * checkMarketRegimeForGrid. It rejects only the one case where the cached
 * MARKET_REGIME is known to describe the symbol being deployed on AND says
 * RANGING; everything else falls through to the EA's own per-deploy ADX
 * check, which measures the deploy's actual symbol/timeframe.
 */
describe("checkMarketRegimeForTrend", () => {
  it("blocks a breakout deploy while the EA calls that same symbol RANGING", () => {
    const result = checkMarketRegimeForTrend({
      regime: "RANGING",
      adx: 12.3,
      regimeSymbol: "EURUSD",
      symbol: "EURUSD",
    });
    expect(result.allowed).toBe(false);
    expect(result.reason).toMatch(/RANGING/);
    expect(result.reason).toMatch(/12\.3/);
  });

  it("allows a breakout deploy while the regime is TRENDING (the regime it wants)", () => {
    expect(
      checkMarketRegimeForTrend({ regime: "TRENDING", adx: 31, regimeSymbol: "EURUSD", symbol: "EURUSD" }).allowed,
    ).toBe(true);
  });

  it("fails open when no regime has been broadcast yet", () => {
    expect(checkMarketRegimeForTrend({ symbol: "EURUSD" }).allowed).toBe(true);
  });

  it("fails open when the cached RANGING reading is for a different symbol", () => {
    // The EA's MarketRegimeAnalyzer is bound to its attached chart symbol, so
    // a RANGING verdict on XAUUSD says nothing about EURUSD. Rejecting here
    // would block a valid deploy on evidence about another instrument.
    expect(
      checkMarketRegimeForTrend({ regime: "RANGING", adx: 9, regimeSymbol: "XAUUSD", symbol: "EURUSD" }).allowed,
    ).toBe(true);
  });

  it("matches symbols case-insensitively", () => {
    expect(
      checkMarketRegimeForTrend({ regime: "RANGING", adx: 9, regimeSymbol: "eurusd", symbol: "EURUSD" }).allowed,
    ).toBe(false);
  });

  it("fails open when a RANGING reading has no symbol attached", () => {
    expect(checkMarketRegimeForTrend({ regime: "RANGING", adx: 9, symbol: "EURUSD" }).allowed).toBe(true);
  });

  it("renders a '?' ADX rather than 'undefined' when the reading carried no ADX", () => {
    const result = checkMarketRegimeForTrend({ regime: "RANGING", regimeSymbol: "EURUSD", symbol: "EURUSD" });
    expect(result.allowed).toBe(false);
    expect(result.reason).toMatch(/ADX \?/);
    expect(result.reason).not.toMatch(/undefined/);
  });

  /**
   * The property that makes the pair worth having: for a given regime
   * verdict on a given symbol, the breakout gate and the grid gate never
   * both allow. Whichever regime the EA reports, at most one of the two
   * strategy families is cleared to open new exposure on it.
   */
  describe("is the inverse of the grid's gate", () => {
    const overlappingRange = { rangeStart: 1.09, rangeEnd: 1.11, currentBid: 1.1, currentAsk: 1.1001 };

    it("RANGING: grid allowed, breakout blocked", () => {
      expect(checkMarketRegimeForGrid({ regime: "RANGING", adx: 11, ...overlappingRange }).allowed).toBe(true);
      expect(
        checkMarketRegimeForTrend({ regime: "RANGING", adx: 11, regimeSymbol: "EURUSD", symbol: "EURUSD" }).allowed,
      ).toBe(false);
    });

    it("TRENDING over the live price: grid blocked, breakout allowed", () => {
      expect(checkMarketRegimeForGrid({ regime: "TRENDING", adx: 31, ...overlappingRange }).allowed).toBe(false);
      expect(
        checkMarketRegimeForTrend({ regime: "TRENDING", adx: 31, regimeSymbol: "EURUSD", symbol: "EURUSD" }).allowed,
      ).toBe(true);
    });
  });
});
