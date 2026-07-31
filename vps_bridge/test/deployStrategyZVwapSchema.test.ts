import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";

/**
 * Wire-level boundary checks for DEPLOY_STRATEGY_Z_VWAP, upstream of
 * zVwapRiskGuard.ts's consecutive-loss guard and gridRiskGuard.ts's
 * risk-percent ceiling.
 */
describe("DEPLOY_STRATEGY_Z_VWAP schema boundaries", () => {
  const basePayload = { deployId: "d1", symbol: "XAUUSD", totalRiskPercent: 1 };

  it("accepts a well-formed minimal payload (atrMultiplier/timeExitCandles omitted)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", basePayload).valid).toBe(true);
  });

  it("accepts a well-formed payload with atrMultiplier/timeExitCandles set", () => {
    const result = validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", {
      ...basePayload,
      atrMultiplier: 2.5,
      timeExitCandles: 5,
    });
    expect(result.valid).toBe(true);
  });

  it("rejects a missing required field", () => {
    const { deployId: _drop, ...rest } = basePayload;
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", rest).valid).toBe(false);
  });

  it("rejects a zero or negative totalRiskPercent (exclusiveMinimum 0)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, totalRiskPercent: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, totalRiskPercent: -1 }).valid).toBe(false);
  });

  it("accepts totalRiskPercent at its schema maximum (20) and rejects past it", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, totalRiskPercent: 20 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, totalRiskPercent: 20.01 }).valid).toBe(false);
  });

  it("rejects a zero or negative atrMultiplier", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, atrMultiplier: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, atrMultiplier: -1 }).valid).toBe(false);
  });

  it("rejects a non-integer or zero timeExitCandles", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, timeExitCandles: 2.5 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, timeExitCandles: 0 }).valid).toBe(false);
  });

  it("rejects an unknown extra field (additionalProperties: false)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_Z_VWAP", { ...basePayload, unexpected: true }).valid).toBe(false);
  });
});
