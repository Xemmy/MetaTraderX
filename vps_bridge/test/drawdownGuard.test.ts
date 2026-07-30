import { describe, expect, it } from "vitest";
import { checkDrawdown } from "../src/risk/drawdownGuard";
import { config } from "../src/config";

/**
 * checkDrawdown is the Maximum Drawdown & Position Limits safety net
 * (CLAUDE.md Phase 6): hard-blocks new EXECUTE_ORDER/DEPLOY_STRATEGY_X
 * commands once floating loss exceeds a percent of account balance.
 * config.risk.maxDrawdownPercent is fixed to 5 for the whole test run via
 * vitest.config.ts's `test.env`, same fixture pattern gridRiskGuard.test.ts
 * uses for maxGridRiskPercent.
 */
describe("checkDrawdown", () => {
  it("uses a maxDrawdownPercent of 5 for this test run (sanity check on the fixture)", () => {
    expect(config.risk.maxDrawdownPercent).toBe(5);
  });

  it("allows a positive floating P&L regardless of magnitude", () => {
    const result = checkDrawdown({ floatingPnl: 5000, accountBalance: 1000 });
    expect(result).toEqual({ allowed: true });
  });

  it("allows a small floating loss under the cap", () => {
    const result = checkDrawdown({ floatingPnl: -30, accountBalance: 1000 });
    expect(result.allowed).toBe(true);
  });

  it("allows a floating loss exactly at the cap boundary", () => {
    const result = checkDrawdown({ floatingPnl: -50, accountBalance: 1000 });
    expect(result.allowed).toBe(true);
  });

  it("rejects a floating loss a hair past the cap", () => {
    const result = checkDrawdown({ floatingPnl: -50.01, accountBalance: 1000 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toMatch(/exceeds the maximum allowed 5%/);
  });

  it("rejects a severe drawdown the same as a blown account would look", () => {
    const result = checkDrawdown({ floatingPnl: -400, accountBalance: 1000 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("40.00%");
  });

  it("fails open when no floating P&L has been cached yet (no BASKET_STATUS seen since connect)", () => {
    const result = checkDrawdown({ accountBalance: 1000 });
    expect(result.allowed).toBe(true);
  });

  it("fails open when no account balance is known yet", () => {
    const result = checkDrawdown({ floatingPnl: -400 });
    expect(result.allowed).toBe(true);
  });

  it("ignores a zero/negative account balance rather than dividing by zero or flipping sign", () => {
    expect(checkDrawdown({ floatingPnl: -50, accountBalance: 0 }).allowed).toBe(true);
    expect(checkDrawdown({ floatingPnl: -50, accountBalance: -1000 }).allowed).toBe(true);
  });

  it("a zero floating P&L is treated as no drawdown, not division-by-zero territory", () => {
    const result = checkDrawdown({ floatingPnl: 0, accountBalance: 1000 });
    expect(result.allowed).toBe(true);
  });
});
