import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ZVwapConsecutiveLossGuard } from "../src/risk/zVwapRiskGuard";
import { config } from "../src/config";

/**
 * High-Frequency Risk Guard: blocks further STRATEGY_Z_VWAP deploys for an
 * account once config.risk.maxZVwapConsecutiveLosses (fixed to 3 for this
 * test run, see vitest.config.ts) consecutive realized losses land on the
 * same server day, resetting at midnight server time.
 */
describe("ZVwapConsecutiveLossGuard", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-01-01T12:00:00"));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("uses a maxZVwapConsecutiveLosses of 3 for this test run (sanity check on the fixture)", () => {
    expect(config.risk.maxZVwapConsecutiveLosses).toBe(3);
  });

  it("allows deploys for an account with no history", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    expect(guard.checkAllowed("acc-1").allowed).toBe(true);
  });

  it("ignores a TRADE_UPDATE CLOSED for a deployId that was never registered", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    guard.recordTradeClosed("unregistered-deploy", -100);
    expect(guard.checkAllowed("acc-1").allowed).toBe(true);
  });

  it("stays allowed after fewer than the limit of consecutive losses", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    guard.registerDeploy("d1", "acc-1");
    guard.registerDeploy("d2", "acc-1");
    guard.recordTradeClosed("d1", -10);
    guard.recordTradeClosed("d2", -10);
    expect(guard.checkAllowed("acc-1").allowed).toBe(true);
  });

  it("blocks once the third consecutive loss lands", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    for (const id of ["d1", "d2", "d3"]) guard.registerDeploy(id, "acc-1");
    guard.recordTradeClosed("d1", -10);
    guard.recordTradeClosed("d2", -10);
    guard.recordTradeClosed("d3", -10);
    const result = guard.checkAllowed("acc-1");
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("3 consecutive losses");
  });

  it("a win resets the consecutive-loss streak", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    for (const id of ["d1", "d2", "d3", "d4"]) guard.registerDeploy(id, "acc-1");
    guard.recordTradeClosed("d1", -10);
    guard.recordTradeClosed("d2", -10);
    guard.recordTradeClosed("d3", 50); // win, resets the streak
    guard.recordTradeClosed("d4", -10);
    expect(guard.checkAllowed("acc-1").allowed).toBe(true);
  });

  it("a zero-profit close does not reset the streak (only a strictly negative net counts as a loss)", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    for (const id of ["d1", "d2", "d3"]) guard.registerDeploy(id, "acc-1");
    guard.recordTradeClosed("d1", -10);
    guard.recordTradeClosed("d2", 0);
    guard.recordTradeClosed("d3", -10);
    // d2's net-zero close neither counts as a loss nor resets the counter,
    // so only 2 actual losses have landed -- still allowed.
    expect(guard.checkAllowed("acc-1").allowed).toBe(true);
  });

  it("keeps each account's streak independent", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    for (const id of ["a1", "a2", "a3"]) guard.registerDeploy(id, "acc-1");
    guard.registerDeploy("b1", "acc-2");
    guard.recordTradeClosed("a1", -10);
    guard.recordTradeClosed("a2", -10);
    guard.recordTradeClosed("a3", -10);
    guard.recordTradeClosed("b1", -10);
    expect(guard.checkAllowed("acc-1").allowed).toBe(false);
    expect(guard.checkAllowed("acc-2").allowed).toBe(true);
  });

  it("resets the block once the server date rolls over past midnight", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    for (const id of ["d1", "d2", "d3"]) guard.registerDeploy(id, "acc-1");
    guard.recordTradeClosed("d1", -10);
    guard.recordTradeClosed("d2", -10);
    guard.recordTradeClosed("d3", -10);
    expect(guard.checkAllowed("acc-1").allowed).toBe(false);

    vi.setSystemTime(new Date("2026-01-02T00:00:01"));
    expect(guard.checkAllowed("acc-1").allowed).toBe(true);
  });

  it("stays blocked for the remainder of the same server day", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    for (const id of ["d1", "d2", "d3"]) guard.registerDeploy(id, "acc-1");
    guard.recordTradeClosed("d1", -10);
    guard.recordTradeClosed("d2", -10);
    guard.recordTradeClosed("d3", -10);

    vi.setSystemTime(new Date("2026-01-01T23:59:59"));
    expect(guard.checkAllowed("acc-1").allowed).toBe(false);
  });

  it("keeps two accounts that reuse a deployId separate when the closing account is known", () => {
    const guard = new ZVwapConsecutiveLossGuard();
    guard.registerDeploy("same-id", "acc-1");
    guard.registerDeploy("same-id", "acc-2");
    for (let i = 0; i < 3; i++) guard.recordTradeClosed("same-id", -10, "acc-2");
    expect(guard.checkAllowed("acc-2").allowed).toBe(false);
    expect(guard.checkAllowed("acc-1").allowed).toBe(true);
  });
});
