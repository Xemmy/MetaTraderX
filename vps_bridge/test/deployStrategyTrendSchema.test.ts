import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

/**
 * Wire-level boundary checks for DEPLOY_STRATEGY_TREND, upstream of
 * trendRiskGuard.ts's regime gate and gridRiskGuard.ts's risk-percent
 * ceiling: required-field/shape enforcement and the parameter bounds that
 * reject a malformed breakout deploy before it reaches either guard or the
 * EA.
 */
describe("DEPLOY_STRATEGY_TREND schema boundaries", () => {
  const basePayload = {
    deployId: "d1",
    symbol: "EURUSD",
    totalRiskPercent: 1,
  };

  it("accepts a minimal payload (everything but deployId/symbol/risk defaults EA-side)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", basePayload).valid).toBe(true);
  });

  it("accepts a fully specified payload", () => {
    const result = validatePayloadForType("DEPLOY_STRATEGY_TREND", {
      ...basePayload,
      entryPeriod: 20,
      exitPeriod: 10,
      atrStopMultiple: 2,
      breakoutBufferAtr: 0.1,
      maxUnits: 4,
      minAdx: 25,
      trailingStop: true,
    });
    expect(result.valid).toBe(true);
  });

  it.each(["deployId", "symbol", "totalRiskPercent"])("rejects a payload missing %s", (field) => {
    const payload: Record<string, unknown> = { ...basePayload };
    delete payload[field];
    const result = validatePayloadForType("DEPLOY_STRATEGY_TREND", payload);
    expect(result.valid).toBe(false);
    expect(result.errors?.join(" ")).toMatch(new RegExp(field));
  });

  it("rejects an unknown field rather than silently dropping it", () => {
    // additionalProperties:false matters more here than usual: a `takeProfit`
    // that validated and was quietly ignored would look like a configured
    // cap that isn't there. There is no TP in this strategy by design.
    const result = validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, takeProfit: 1.2 });
    expect(result.valid).toBe(false);
  });

  it("rejects a zero or negative totalRiskPercent", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, totalRiskPercent: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, totalRiskPercent: -1 }).valid).toBe(false);
  });

  it("caps totalRiskPercent at 20, matching every other deploy type", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, totalRiskPercent: 20 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, totalRiskPercent: 20.1 }).valid).toBe(
      false,
    );
  });

  it("bounds maxUnits to the EA's TREND_MAX_UNITS ticket array (8)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, maxUnits: 8 }).valid).toBe(true);
    const result = validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, maxUnits: 9 });
    expect(result.valid).toBe(false);
    expect(result.errors?.join(" ")).toMatch(/maxUnits/);
  });

  it("rejects maxUnits below 1 and non-integer unit counts", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, maxUnits: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, maxUnits: 2.5 }).valid).toBe(false);
  });

  it("rejects a non-integer Donchian period", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, entryPeriod: 20.5 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, exitPeriod: 10.5 }).valid).toBe(false);
  });

  it("rejects a Donchian period below 2 (a 1-bar channel is just the previous bar)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, entryPeriod: 1 }).valid).toBe(false);
  });

  it("rejects a zero or negative atrStopMultiple (every unit must carry a real stop)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, atrStopMultiple: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, atrStopMultiple: -2 }).valid).toBe(false);
  });

  it("allows breakoutBufferAtr of exactly 0 (the textbook no-buffer rule)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, breakoutBufferAtr: 0 }).valid).toBe(true);
  });

  it("rejects a negative breakoutBufferAtr (it would trigger INSIDE the channel)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, breakoutBufferAtr: -0.1 }).valid).toBe(
      false,
    );
  });

  it("bounds minAdx to the indicator's own 0-100 range", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, minAdx: 0 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, minAdx: 100 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_TREND", { ...basePayload, minAdx: 101 }).valid).toBe(false);
  });

  it("is on the forwarded-to-EA allowlist (a validated deploy that never reaches the EA is a silent no-op)", () => {
    expect(forwardedToEa).toContain("DEPLOY_STRATEGY_TREND");
  });
});
