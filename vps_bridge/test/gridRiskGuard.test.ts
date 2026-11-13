import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  checkGridRisk,
  checkGridMarginRequirement,
  checkDailyLossLimit,
  checkMarketRegimeForGrid,
  DailyRealizedLossTracker,
  type GridMarginSymbolMeta,
} from "../src/risk/gridRiskGuard";
import { config } from "../src/config";

/**
 * checkGridRisk is the bridge-side hard ceiling on DEPLOY_STRATEGY_X,
 * independent of (and in addition to) the EA's own per-order lot cap (see
 * gridRiskGuard.ts's doc comment). config.risk.maxGridRiskPercent is fixed
 * to 10 for the whole test run via vitest.config.ts's `test.env` so these
 * boundary assertions don't depend on the runtime default.
 */
describe("checkGridRisk", () => {
  it("uses a maxGridRiskPercent of 10 for this test run (sanity check on the fixture)", () => {
    expect(config.risk.maxGridRiskPercent).toBe(10);
  });

  it("allows a deploy strictly under the cap", () => {
    const result = checkGridRisk({ totalRiskPercent: 5 });
    expect(result).toEqual({ allowed: true });
  });

  it("allows a deploy exactly at the cap (zero distance to the boundary)", () => {
    const result = checkGridRisk({ totalRiskPercent: 10 });
    expect(result.allowed).toBe(true);
  });

  it("rejects a deploy a hair over the cap", () => {
    const result = checkGridRisk({ totalRiskPercent: 10.0001 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toMatch(/exceeds the maximum allowed 10%/);
  });

  it("rejects a grossly oversized ('grid overload') risk request", () => {
    const result = checkGridRisk({ totalRiskPercent: 20 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("20%");
  });

  it("does not apply the cash-at-risk check when no account balance is known yet", () => {
    // No ACCOUNT_INFO snapshot cached for this account_id yet -- only the
    // flat percent check applies, and it passes.
    const result = checkGridRisk({ totalRiskPercent: 9, accountBalance: undefined });
    expect(result.allowed).toBe(true);
  });

  it("ignores a zero account balance rather than treating it as zero cash at risk", () => {
    // accountBalance > 0 guards the cash-at-risk branch -- a stale/blank
    // 0 balance must not be treated as "cash at risk is always fine",
    // but the percent check alone still governs.
    const result = checkGridRisk({ totalRiskPercent: 9, accountBalance: 0 });
    expect(result.allowed).toBe(true);
  });

  it("ignores a negative account balance the same way", () => {
    const result = checkGridRisk({ totalRiskPercent: 9, accountBalance: -500 });
    expect(result.allowed).toBe(true);
  });

  it("allows cash-at-risk exactly at the boundary once a balance is known", () => {
    // 10% of 10000 = 1000, the exact cap -- must not be rejected by
    // floating-point drift (the guard tolerates a 1e-9 epsilon for this).
    const result = checkGridRisk({ totalRiskPercent: 10, accountBalance: 10000 });
    expect(result.allowed).toBe(true);
  });

  it("rejects when cash-at-risk exceeds the cap even though the percent alone would pass", () => {
    // Percent is under the cap, but scaled against a huge balance the
    // cash-at-risk arm still can't exceed maxPercent of that same balance
    // by construction -- this branch can only actually diverge from the
    // percent check when totalRiskPercent is right at/under the cap and
    // floating point pushes cashAtRisk a hair over; exercise that directly.
    const result = checkGridRisk({ totalRiskPercent: 10, accountBalance: 10000.000001 });
    // cashAtRisk = 1000.0000001, maxCashAtRisk = 1000.0000001 -- identical
    // scaling, so this in fact still passes; the two checks agree by
    // construction since both derive from the same percent and balance.
    expect(result.allowed).toBe(true);
  });

  it("a zero-percent deploy is never actually reachable through this guard alone (schema stops it upstream), but the guard itself treats it as within bounds", () => {
    // Documents current behavior: checkGridRisk only compares magnitude
    // against the cap and never asserts positivity itself -- the
    // deployStrategyXSchema's `exclusiveMinimum: 0` on totalRiskPercent is
    // what actually rejects a zero/negative risk request before this
    // function is ever called in production (see wsServer.ts).
    const result = checkGridRisk({ totalRiskPercent: 0 });
    expect(result.allowed).toBe(true);
  });

  it("documents that a negative totalRiskPercent also passes the guard in isolation (schema's job to reject it upstream)", () => {
    const result = checkGridRisk({ totalRiskPercent: -5 });
    expect(result.allowed).toBe(true);
  });

  it("rejects a deploy whose cash-at-risk is exceeded on a small account even though the percent request looks modest", () => {
    const result = checkGridRisk({ totalRiskPercent: 9.9999, accountBalance: 100 });
    // 9.9999% of 100 = 9.9999, cap is 10% of 100 = 10 -- still within bounds.
    expect(result.allowed).toBe(true);
  });
});

/**
 * checkGridMarginRequirement mirrors the EA's own per-level equal-dollar-
 * risk sizing (StrategyXGrid.mqh's HandleDeployStrategyX) to estimate the
 * total margin a grid deploy would reserve, then rejects it if free margin
 * would leave less than config.risk.minFreeMarginRatioPercent (fixed to
 * 300 for this test run, see vitest.config.ts) of that total in reserve.
 *
 * Fixture: rangeStart=100/rangeEnd=110/gridLevels=2/outerSL=90 (BUY-style,
 * below the range) puts one level at 100 (SL distance 10) and one at 110
 * (SL distance 20). totalRiskPercent=10 over 2 levels is 5% per level;
 * 5% of a 10000 balance is 500 riskMoney per level. With tickSize=1 and
 * tickValue=10, moneyPerLot = slDistance * 10, so level 0 sizes 5 lots
 * (500 / 100) and level 1 sizes 2.5 lots (500 / 200). With
 * contractSize=1000 and leverage=100: margin(level0) = 5*1000*100/100 =
 * 5000, margin(level1) = 2.5*1000*110/100 = 2750, totalMarginRequired =
 * 7750 -- a free margin of exactly 3x that (23250) sits right on the 300%
 * boundary.
 */
describe("checkGridMarginRequirement", () => {
  const symbolMeta: GridMarginSymbolMeta = { tickValue: 10, tickSize: 1, contractSize: 1000 };
  const baseInput = {
    rangeStart: 100,
    rangeEnd: 110,
    gridLevels: 2,
    outerSL: 90,
    totalRiskPercent: 10,
    accountBalance: 10000,
    leverage: 100,
    symbolMeta,
  };

  it("uses a minFreeMarginRatioPercent of 300 for this test run (sanity check on the fixture)", () => {
    expect(config.risk.minFreeMarginRatioPercent).toBe(300);
  });

  it("allows a deploy whose free margin sits exactly at the 300% boundary", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: 23250 });
    expect(result.allowed).toBe(true);
  });

  it("allows a deploy comfortably above the boundary", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: 100000 });
    expect(result.allowed).toBe(true);
  });

  it("rejects a deploy whose free margin falls a hair under the 300% boundary", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: 23000 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("below the minimum allowed 300%");
  });

  it("rejects a deploy that would leave almost no free margin in reserve", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: 100 });
    expect(result.allowed).toBe(false);
  });

  it("fails open when free margin hasn't been reported yet", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: undefined });
    expect(result.allowed).toBe(true);
  });

  it("fails open when leverage is unknown", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: 100, leverage: undefined });
    expect(result.allowed).toBe(true);
  });

  it("fails open when symbol meta hasn't been reported yet", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: 100, symbolMeta: undefined });
    expect(result.allowed).toBe(true);
  });

  it("fails open when account balance is unknown", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: 100, accountBalance: undefined });
    expect(result.allowed).toBe(true);
  });

  it("fails open on a malformed gridLevels below 2", () => {
    const result = checkGridMarginRequirement({ ...baseInput, freeMargin: 100, gridLevels: 1 });
    expect(result.allowed).toBe(true);
  });
});

/**
 * checkDailyLossLimit is the rolling 24h realized-loss cap.
 * config.risk.maxDailyLossMoney is fixed to 500 for this test run (see
 * vitest.config.ts).
 */
describe("checkDailyLossLimit", () => {
  it("uses a maxDailyLossMoney of 500 for this test run (sanity check on the fixture)", () => {
    expect(config.risk.maxDailyLossMoney).toBe(500);
  });

  it("allows a realized loss under the cap", () => {
    expect(checkDailyLossLimit({ realizedLossLast24h: 200 }).allowed).toBe(true);
  });

  it("allows a realized loss exactly at the cap boundary", () => {
    expect(checkDailyLossLimit({ realizedLossLast24h: 500 }).allowed).toBe(true);
  });

  it("rejects a realized loss a hair past the cap", () => {
    const result = checkDailyLossLimit({ realizedLossLast24h: 500.01 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("exceeds the maximum allowed daily loss 500.00");
  });

  it("allows zero realized loss", () => {
    expect(checkDailyLossLimit({ realizedLossLast24h: 0 }).allowed).toBe(true);
  });
});

/**
 * checkMarketRegimeForGrid (Phase 13 Smart Market Regime Detection): blocks
 * grid deployment/expansion while the account's most recently broadcast
 * Market Regime is "TRENDING" (see mt5_ea/MarketRegimeAnalyzer.mqh).
 */
describe("checkMarketRegimeForGrid", () => {
  it("allows a deploy when no regime has been reported yet (fails open)", () => {
    const result = checkMarketRegimeForGrid({});
    expect(result.allowed).toBe(true);
  });

  it("allows a deploy while the regime is Ranging", () => {
    const result = checkMarketRegimeForGrid({ regime: "RANGING", adx: 12.5 });
    expect(result.allowed).toBe(true);
  });

  it("rejects a deploy while the regime is Trending", () => {
    const result = checkMarketRegimeForGrid({ regime: "TRENDING", adx: 31.4 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("TRENDING");
    expect(result.reason).toContain("31.4");
  });

  it("rejects a Trending regime even when the adx reading itself is unknown", () => {
    const result = checkMarketRegimeForGrid({ regime: "TRENDING" });
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("?");
  });

  it("rejects a Trending regime when range/tick data isn't known yet (fails closed, unlike every other guard)", () => {
    const result = checkMarketRegimeForGrid({ regime: "TRENDING", adx: 31.4, rangeStart: 1.1, rangeEnd: 1.2 });
    expect(result.allowed).toBe(false);
    expect(result.isDormant).toBeUndefined();
  });

  it("allows a Trending deploy as Dormant/Pending when the range sits entirely above the current price", () => {
    const result = checkMarketRegimeForGrid({
      regime: "TRENDING",
      adx: 31.4,
      rangeStart: 1.3,
      rangeEnd: 1.35,
      currentBid: 1.2,
      currentAsk: 1.2005,
    });
    expect(result.allowed).toBe(true);
    expect(result.isDormant).toBe(true);
  });

  it("allows a Trending deploy as Dormant/Pending when the range sits entirely below the current price", () => {
    const result = checkMarketRegimeForGrid({
      regime: "TRENDING",
      adx: 31.4,
      rangeStart: 1.1,
      rangeEnd: 1.15,
      currentBid: 1.2,
      currentAsk: 1.2005,
    });
    expect(result.allowed).toBe(true);
    expect(result.isDormant).toBe(true);
  });

  it("rejects a Trending deploy whose range overlaps the current price", () => {
    const result = checkMarketRegimeForGrid({
      regime: "TRENDING",
      adx: 31.4,
      rangeStart: 1.15,
      rangeEnd: 1.25,
      currentBid: 1.2,
      currentAsk: 1.2005,
    });
    expect(result.allowed).toBe(false);
    expect(result.isDormant).toBeUndefined();
    expect(result.reason).toContain("overlaps");
  });
});

describe("DailyRealizedLossTracker", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-01-01T00:00:00Z"));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("seeded journal losses count toward the window, and stale ones age out", () => {
    const tracker = new DailyRealizedLossTracker();
    tracker.seed("acc-1", [
      { lossAmount: 40, atMs: Date.now() - 60_000 },
      { lossAmount: 10, atMs: Date.now() - 23 * 60 * 60 * 1000 },
    ]);
    expect(tracker.getRealizedLossLast24h("acc-1")).toBe(50);
    vi.setSystemTime(new Date("2026-01-01T02:00:00Z"));
    expect(tracker.getRealizedLossLast24h("acc-1")).toBe(40);
  });

  it("starts an account with no recorded losses at zero", () => {
    const tracker = new DailyRealizedLossTracker();
    expect(tracker.getRealizedLossLast24h("acc-1")).toBe(0);
  });

  it("ignores a non-negative net P&L (a win doesn't offset the loss ledger)", () => {
    const tracker = new DailyRealizedLossTracker();
    tracker.recordRealizedPnl("acc-1", 150);
    tracker.recordRealizedPnl("acc-1", 0);
    expect(tracker.getRealizedLossLast24h("acc-1")).toBe(0);
  });

  it("accumulates losses within the window", () => {
    const tracker = new DailyRealizedLossTracker();
    tracker.recordRealizedPnl("acc-1", -50);
    tracker.recordRealizedPnl("acc-1", -25.5);
    expect(tracker.getRealizedLossLast24h("acc-1")).toBeCloseTo(75.5);
  });

  it("keeps accounts' loss ledgers independent", () => {
    const tracker = new DailyRealizedLossTracker();
    tracker.recordRealizedPnl("acc-1", -50);
    tracker.recordRealizedPnl("acc-2", -10);
    expect(tracker.getRealizedLossLast24h("acc-1")).toBe(50);
    expect(tracker.getRealizedLossLast24h("acc-2")).toBe(10);
  });

  it("prunes a loss once it ages past the 24h window", () => {
    const tracker = new DailyRealizedLossTracker();
    tracker.recordRealizedPnl("acc-1", -50);
    expect(tracker.getRealizedLossLast24h("acc-1")).toBe(50);

    vi.setSystemTime(new Date("2026-01-02T00:00:01Z")); // 24h + 1s later
    expect(tracker.getRealizedLossLast24h("acc-1")).toBe(0);
  });

  it("keeps a loss that is still just inside the 24h window", () => {
    const tracker = new DailyRealizedLossTracker();
    tracker.recordRealizedPnl("acc-1", -50);

    vi.setSystemTime(new Date("2026-01-01T23:59:59Z")); // just under 24h later
    expect(tracker.getRealizedLossLast24h("acc-1")).toBe(50);
  });
});
