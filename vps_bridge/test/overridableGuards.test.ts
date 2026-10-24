import { describe, expect, it } from "vitest";
import { OVERRIDABLE_GUARDS, isOverridden } from "../src/risk/overridableGuards";

/**
 * The "Trade Anyway" override. These tests are the real safety net for the
 * feature: the gating in wsServer.ts can't be exercised here (there is no WS
 * harness in this repo), so the scoping rules are asserted directly.
 */
describe("isOverridden", () => {
  it("honours an override that names the guard actually firing", () => {
    expect(isOverridden("MARKET_REGIME_TRENDING", "MARKET_REGIME_TRENDING")).toBe(true);
  });

  it("ignores an absent override", () => {
    expect(isOverridden("MARKET_REGIME_TRENDING", undefined)).toBe(false);
  });

  it("does not let an override for one guard carry past a different guard", () => {
    // The scoping rule that makes this safe: a client holding a legitimate
    // trend override must not ride it through the drawdown check that runs
    // on the same message.
    expect(isOverridden("DRAWDOWN_LIMIT_EXCEEDED", "MARKET_REGIME_TRENDING")).toBe(false);
    expect(isOverridden("MARGIN_REQUIREMENT_EXCEEDED", "MARKET_REGIME_TRENDING")).toBe(false);
  });

  it("ignores a capital-protection code even when the client names it exactly", () => {
    // Defence in depth: the schema enum should already reject these, but an
    // older schema or a hand-rolled client must not be able to opt out of
    // account-blowup protection just by asking.
    for (const code of [
      "DRAWDOWN_LIMIT_EXCEEDED",
      "DAILY_LOSS_LIMIT_EXCEEDED",
      "GRID_RISK_EXCEEDED",
      "MARGIN_REQUIREMENT_EXCEEDED",
      "ZVWAP_CONSECUTIVE_LOSS_LIMIT",
    ]) {
      expect(isOverridden(code, code), code).toBe(false);
    }
  });

  it("ignores an unrecognised code", () => {
    expect(isOverridden("SOMETHING_NEW", "SOMETHING_NEW")).toBe(false);
  });

  it("honours a slippage override only for that exact guard", () => {
    expect(isOverridden("SLIPPAGE_EXCEEDED", "SLIPPAGE_EXCEEDED")).toBe(true);
    expect(isOverridden("DRAWDOWN_LIMIT_EXCEEDED", "SLIPPAGE_EXCEEDED")).toBe(false);
  });

  it("keeps the allow-list to judgement guards only", () => {
    expect([...OVERRIDABLE_GUARDS]).toEqual(["MARKET_REGIME_TRENDING", "SLIPPAGE_EXCEEDED"]);
  });
});
