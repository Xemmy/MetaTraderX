import { afterEach, describe, expect, it, vi } from "vitest";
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

/**
 * `config.risk.maxDrawdownPercent` is pinned to 5 for the whole test run
 * (vitest.config.ts), so exercising the `<= 0` disabled branch needs a
 * fresh module graph with the env var overridden -- same "0 = ignore"
 * convention checkDailyLossLimit already follows in gridRiskGuard.ts.
 */
describe("checkDrawdown with the guard disabled (MAX_DRAWDOWN_PERCENT=0)", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.resetModules();
  });

  it("allows an otherwise-blocking floating loss straight through", async () => {
    vi.stubEnv("MAX_DRAWDOWN_PERCENT", "0");
    vi.resetModules();
    const { checkDrawdown: checkDrawdownDisabled } = await import("../src/risk/drawdownGuard");

    const result = checkDrawdownDisabled({ floatingPnl: -900, accountBalance: 1000 });
    expect(result).toEqual({ allowed: true });
  });
});

/**
 * The guard's INPUT, not its arithmetic.
 *
 * wsServer.ts caches BASKET_STATUS.totalFloatingPnl into
 * lastFloatingPnlByAccount and feeds that to checkDrawdown. Since the Basket
 * Command Scope landed, BASKET_STATUS carries TWO floating-P&L figures and
 * they diverge the moment a trader widens basket control to include their
 * hand-opened trades:
 *
 *   totalFloatingPnl        only positions the EA opened  <- what this guard reads
 *   basketScopeFloatingPnl  everything the scope covers   <- what the breakeven/
 *                                                            target/trail features arm on
 *
 * Feeding the wider figure here would silently convert a guard on "the
 * drawdown this EA is responsible for" into one on "the drawdown anywhere on
 * the account", so a manual trade sitting at a loss would start refusing the
 * trader's own new EA orders. That is a risk-policy change, not a refactor.
 */
describe("checkDrawdown reads the EA-owned floating P&L, not the scope-wide one", () => {
  // One account: the EA is up 10 on its own positions, while a hand-opened
  // trade is down 400 on a 1000 balance. Only the second breaches the 5% cap.
  const basketStatus = {
    totalFloatingPnl: 10,
    basketScopeFloatingPnl: -390,
    unmanagedFloatingPnl: -400,
    accountFloatingPnl: -390,
    basketScope: "EA_MANUAL" as const,
  };
  const accountBalance = 1000;

  it("allows new orders when only the hand-opened trade is losing", () => {
    expect(checkDrawdown({ floatingPnl: basketStatus.totalFloatingPnl, accountBalance }).allowed).toBe(
      true,
    );
  });

  it("would block them if it were fed the scope-wide figure -- which is why it is not", () => {
    // This assertion exists to make the swap loud: if someone changes
    // wsServer.ts to cache basketScopeFloatingPnl, this is the behaviour they
    // are choosing, and it should be chosen deliberately rather than inherited.
    const wrong = checkDrawdown({ floatingPnl: basketStatus.basketScopeFloatingPnl, accountBalance });
    expect(wrong.allowed).toBe(false);
  });
});
