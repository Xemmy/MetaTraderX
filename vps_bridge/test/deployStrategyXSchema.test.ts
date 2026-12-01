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

  it("accepts the maximum grid size (500 levels, matching the EA's base-1000 magic-number encoding)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridLevels: 500 }).valid).toBe(true);
  });

  it("rejects a 'grid overload' request past the maximum size (501 levels)", () => {
    const result = validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridLevels: 501 });
    expect(result.valid).toBe(false);
    expect(result.errors?.join(" ")).toMatch(/gridLevels/);
  });

  it("rejects a non-integer gridLevels", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridLevels: 5.5 }).valid).toBe(false);
  });

  it("accepts totalRiskPercent at the untiered ceiling (20)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, totalRiskPercent: 20 }).valid).toBe(true);
  });

  // The schema's own bound is 100 (a FULL grid); the 20% ceiling for an
  // untiered grid is a cross-field rule, tested in gridRiskTier.test.ts.
  it("accepts totalRiskPercent at its schema maximum (100, a FULL grid)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, totalRiskPercent: 100 }).valid).toBe(true);
  });

  it("rejects totalRiskPercent above its schema maximum", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, totalRiskPercent: 100.01 }).valid).toBe(false);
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

  /**
   * Scalp Grid profit cycle. The point of every one of these being optional
   * is that the mode is opt-in: the first test here is the regression that
   * matters most, since a payload with none of these fields must keep
   * deploying exactly as it did before they existed.
   */
  describe("Scalp Grid profit cycle fields", () => {
    it("accepts a payload carrying none of them (unchanged pre-Scalp-Grid behaviour)", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", basePayload).valid).toBe(true);
    });

    it("accepts a fully specified profit cycle", () => {
      const result = validatePayloadForType("DEPLOY_STRATEGY_X", {
        ...basePayload,
        gridTpPercent: 0.25,
        gridTrailArmPercent: 0.15,
        gridTrailGiveBackPercent: 40,
        gridCycles: 3,
        autoRecenter: true,
      });
      expect(result.valid).toBe(true);
    });

    it("rejects a zero gridTpPercent (exclusiveMinimum -- omit the field to disable it, don't send 0)", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridTpPercent: 0 }).valid).toBe(false);
    });

    it("accepts gridTpPercent at its schema ceiling and rejects it above", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridTpPercent: 5 }).valid).toBe(true);
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridTpPercent: 5.01 }).valid).toBe(false);
    });

    it("accepts gridTrailArmPercent at its schema ceiling and rejects it above", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridTrailArmPercent: 5 }).valid).toBe(true);
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridTrailArmPercent: 5.01 }).valid).toBe(false);
    });

    it("rejects a 100% give-back (exclusiveMaximum -- the lock could never detect it)", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridTrailGiveBackPercent: 100 }).valid).toBe(false);
    });

    it("accepts a give-back just under 100%", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridTrailGiveBackPercent: 99.9 }).valid).toBe(true);
    });

    it("accepts gridCycles: 1 (the one-shot deploy) as the minimum", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridCycles: 1 }).valid).toBe(true);
    });

    it("rejects gridCycles: 0 -- a deploy that runs zero times is meaningless", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridCycles: 0 }).valid).toBe(false);
    });

    it("accepts gridCycles at the ceiling and rejects it above", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridCycles: 10 }).valid).toBe(true);
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridCycles: 11 }).valid).toBe(false);
    });

    it("rejects a fractional gridCycles", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridCycles: 2.5 }).valid).toBe(false);
    });

    it("rejects a non-boolean autoRecenter", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, autoRecenter: "yes" }).valid).toBe(false);
    });

    it("still rejects an unknown field (additionalProperties stays closed)", () => {
      expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...basePayload, gridScalpMode: true }).valid).toBe(false);
    });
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

  it("rejects volume above the 1000-lot schema ceiling", () => {
    // Raised from 100 alongside mt5_ea's InpMaxLotCap gaining a 0 =
    // unlimited state and EA-side splitting against the broker's own max
    // (docs/DRAWDOWN_AND_LOTCAP_PLAN.md) -- still a real sanity ceiling
    // against a stray extra digit, just no longer one that makes "unlimited"
    // unreachable from the app.
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, volume: 1000.01 }).valid).toBe(false);
  });

  it("accepts volume exactly at the 1000-lot ceiling, well above the old 100-lot one", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, volume: 1000 }).valid).toBe(true);
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, volume: 100 }).valid).toBe(true);
  });

  it("rejects a zero volume", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", { ...basePayload, volume: 0 }).valid).toBe(false);
  });
});
