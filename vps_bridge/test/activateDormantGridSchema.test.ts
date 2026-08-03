import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

describe("ACTIVATE_DORMANT_GRID", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "ACTIVATE_DORMANT_GRID",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { orderId: "deploy-1" },
      }).valid,
    ).toBe(true);
  });

  it("requires orderId", () => {
    expect(validatePayloadForType("ACTIVATE_DORMANT_GRID", { orderId: "deploy-1" }).valid).toBe(true);
    expect(validatePayloadForType("ACTIVATE_DORMANT_GRID", {}).valid).toBe(false);
    expect(validatePayloadForType("ACTIVATE_DORMANT_GRID", { orderId: "" }).valid).toBe(false);
  });

  it("rejects unexpected fields", () => {
    expect(validatePayloadForType("ACTIVATE_DORMANT_GRID", { orderId: "d", force: true }).valid).toBe(false);
  });
});

describe("DEPLOY_STRATEGY_X overrideGuard", () => {
  const base = {
    deployId: "deploy-1",
    symbol: "XAUUSD",
    direction: "BUY",
    rangeStart: 4039,
    rangeEnd: 4046.797,
    gridLevels: 5,
    outerSL: 4030,
    totalRiskPercent: 2,
  };

  it("accepts the one allow-listed guard code", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, overrideGuard: "MARKET_REGIME_TRENDING" }).valid).toBe(
      true,
    );
  });

  it("rejects a capital-protection code at the schema boundary", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, overrideGuard: "DRAWDOWN_LIMIT_EXCEEDED" }).valid).toBe(
      false,
    );
  });

  it("still accepts a deploy with no override at all", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", base).valid).toBe(true);
  });
});
