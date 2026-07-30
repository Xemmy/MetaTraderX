import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";

/**
 * Wire-level boundary checks for DEPLOY_STRATEGY_X, upstream of
 * gridRiskGuard.ts's risk-percent ceiling: gridLevels/totalRiskPercent
 * bounds and required-field/shape enforcement that reject a malformed or
 * "overloaded" grid deploy before it ever reaches checkGridRisk or the EA.
 */
describe("DEPLOY_STRATEGY_X schema boundaries", () => {
  const basePayload = {
    deployId: "d1",
    symbol: "EURUSD",
    direction: "BUY",
    rangeStart: 1.09,
    rangeEnd: 1.1,
    gridLevels: 5,
    outerSL: 1.08,
    totalRiskPercent: 2,
  };

  it("accepts a well-formed payload", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", basePayload).valid).toBe(true);
  });

  it("accepts the minimum grid size (2 levels)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridLevels: 2 }).valid).toBe(true);
  });

  it("rejects a grid below the minimum size (1 level -- nothing to grid)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridLevels: 1 }).valid).toBe(false);
  });

  it("accepts the maximum grid size (20 levels)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridLevels: 20 }).valid).toBe(true);
  });

  it("rejects a 'grid overload' request past the maximum size (21 levels)", () => {
    const result = validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridLevels: 21 });
    expect(result.valid).toBe(false);
    expect(result.errors?.join(" ")).toMatch(/gridLevels/);
  });

  it("rejects a non-integer gridLevels", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridLevels: 5.5 }).valid).toBe(false);
  });

  it("accepts totalRiskPercent at its schema maximum (20)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, totalRiskPercent: 20 }).valid).toBe(true);
  });

  it("rejects totalRiskPercent above its schema maximum", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, totalRiskPercent: 20.01 }).valid).toBe(false);
  });

  it("rejects a zero totalRiskPercent (exclusiveMinimum 0 -- 'zero distance' risk request)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, totalRiskPercent: 0 }).valid).toBe(false);
  });

  it("rejects a negative totalRiskPercent", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, totalRiskPercent: -1 }).valid).toBe(false);
  });

  it("rejects a zero rangeStart/rangeEnd/outerSL (exclusiveMinimum 0 -- no such thing as a zero price)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, rangeStart: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, rangeEnd: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, outerSL: 0 }).valid).toBe(false);
  });

  it("does not itself reject rangeStart === rangeEnd (zero-width range) -- that's caught downstream (app's grid_calculator.dart / EA), not at the schema layer", () => {
    // Documents the current validation boundary: the schema only checks
    // each field's own type/positivity, not cross-field relationships like
    // "the range must have width" or "outerSL must clear the whole range
    // for direction" -- those live in grid_calculator.dart's
    // validateGridOuterStopLoss and the EA's HandleDeployStrategyX.
    const result = validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, rangeStart: 1.1, rangeEnd: 1.1 });
    expect(result.valid).toBe(true);
  });

  it("rejects an invalid direction", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, direction: "SIDEWAYS" }).valid).toBe(false);
  });

  it("rejects an unknown extra field (additionalProperties: false)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, unexpected: true }).valid).toBe(false);
  });

  it("rejects a missing required field", () => {
    const { deployId: _drop, ...rest } = basePayload;
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", rest).valid).toBe(false);
  });

  it("accepts optional tp1/tp2/tp3 as positive prices and rejects a zero one", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, tp1: 1.105, tp2: 1.11, tp3: 1.115 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, tp1: 0 }).valid).toBe(false);
  });
});

describe("EXECUTE_ORDER schema boundaries", () => {
  const basePayload = { orderId: "o1", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 };

  it("rejects an order with no stop loss (CLAUDE.md: bridge rejects SL-less orders)", () => {
    const { stopLoss: _drop, ...rest } = basePayload;
    expect(validatePayloadForType("EXECUTE_ORDER", rest).valid).toBe(false);
  });

  it("rejects a zero or negative stop loss", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, stopLoss: 0 }).valid).toBe(false);
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, stopLoss: -1 }).valid).toBe(false);
  });

  it("rejects volume above the 100-lot schema ceiling", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, volume: 100.01 }).valid).toBe(false);
  });

  it("accepts volume exactly at the 100-lot ceiling", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, volume: 100 }).valid).toBe(true);
  });

  it("rejects a zero volume", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, volume: 0 }).valid).toBe(false);
  });
});
