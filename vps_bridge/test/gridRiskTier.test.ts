import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";
import {
  checkGridMarginRequirement,
  checkGridRisk,
  checkGridRiskTier,
  gridLevelPrices,
  GRID_RISK_TIER_PERCENT,
} from "../src/risk/gridRiskGuard";
import { checkGridModifyRisk } from "../src/risk/gridModifyRiskGuard";
import { config } from "../src/config";

/**
 * Fixed-lot grids ("0.05 per order, as many orders as fit") and their Half /
 * Full risk tiers: DEPLOY_STRATEGY_X.lotPerLevel / tpParts / riskTier.
 */
const base = {
  deployId: "d-signal",
  symbol: "XAUUSD",
  direction: "BUY",
  rangeStart: 3602,
  rangeEnd: 3607,
  gridLevels: 9,
  outerSL: 3594,
  totalRiskPercent: 50,
  lotPerLevel: 0.05,
  tpParts: 4,
  riskTier: "HALF",
  tp1: 3612,
  tp2: 3620,
  tp3: 3630,
};

describe("DEPLOY_STRATEGY_X fixed-lot fields (schema)", () => {
  it("accepts the signal grid: fixed lot, four parts, Half tier", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", base).valid).toBe(true);
  });

  it("bounds lotPerLevel to (0, 1]", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotPerLevel: 1 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotPerLevel: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotPerLevel: -0.05 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotPerLevel: 1.01 }).valid).toBe(false);
  });

  it("only knows 3 or 4 TP parts", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, tpParts: 3 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, tpParts: 2 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, tpParts: 5 }).valid).toBe(false);
  });

  it("only knows the HALF and FULL tiers", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, riskTier: "FULL", totalRiskPercent: 100 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, riskTier: "DOUBLE" }).valid).toBe(false);
  });
});

describe("checkGridRiskTier", () => {
  it("lets an untiered grid up to 20% through, as the schema did before tiers", () => {
    expect(checkGridRiskTier({ totalRiskPercent: 20 }).allowed).toBe(true);
    expect(checkGridRiskTier({ totalRiskPercent: 20, lotPerLevel: 0.05 }).allowed).toBe(true);
  });

  it("refuses an untiered grid over 20%", () => {
    const result = checkGridRiskTier({ totalRiskPercent: 25, lotPerLevel: 0.05 });
    expect(result.allowed).toBe(false);
    expect(result.code).toBe("GRID_RISK_EXCEEDED");
  });

  it("pairs each tier with exactly its own percent", () => {
    expect(checkGridRiskTier({ totalRiskPercent: 50, riskTier: "HALF", lotPerLevel: 0.05 }).allowed).toBe(true);
    expect(checkGridRiskTier({ totalRiskPercent: 100, riskTier: "FULL", lotPerLevel: 0.05 }).allowed).toBe(true);
    expect(checkGridRiskTier({ totalRiskPercent: 100, riskTier: "HALF", lotPerLevel: 0.05 }).allowed).toBe(false);
    expect(checkGridRiskTier({ totalRiskPercent: 70, riskTier: "FULL", lotPerLevel: 0.05 }).allowed).toBe(false);
    expect(checkGridRiskTier({ totalRiskPercent: 10, riskTier: "HALF", lotPerLevel: 0.05 }).allowed).toBe(false);
  });

  it("requires a fixed lot for a tier", () => {
    const result = checkGridRiskTier({ totalRiskPercent: 50, riskTier: "HALF" });
    expect(result.allowed).toBe(false);
    expect(result.code).toBe("INVALID_PAYLOAD");
  });

  it("refuses a tiered grid that would recycle", () => {
    expect(checkGridRiskTier({ totalRiskPercent: 50, riskTier: "HALF", lotPerLevel: 0.05, gridCycles: 2 }).allowed).toBe(false);
    expect(checkGridRiskTier({ totalRiskPercent: 50, riskTier: "HALF", lotPerLevel: 0.05, gridCycles: 1 }).allowed).toBe(true);
  });

  it("refuses a fixed lot together with a lot split", () => {
    const result = checkGridRiskTier({ totalRiskPercent: 5, lotPerLevel: 0.05, lotWeights: [1, 1] });
    expect(result.allowed).toBe(false);
    expect(result.code).toBe("INVALID_PAYLOAD");
  });

  it("maps the tiers to 50 and 100", () => {
    expect(GRID_RISK_TIER_PERCENT).toEqual({ HALF: 50, FULL: 100 });
  });
});

describe("checkGridRisk with a tier", () => {
  it("still caps an untiered grid at the bridge-wide maximum", () => {
    expect(checkGridRisk({ totalRiskPercent: config.risk.maxGridRiskPercent + 1 }).allowed).toBe(false);
  });

  it("does not apply the bridge-wide cap to a tiered grid", () => {
    expect(checkGridRisk({ totalRiskPercent: 50, riskTier: "HALF" }).allowed).toBe(true);
    expect(checkGridRisk({ totalRiskPercent: 100, riskTier: "FULL" }).allowed).toBe(true);
  });
});

describe("gridLevelPrices", () => {
  it("walks the range from its low edge, both edges included", () => {
    expect(gridLevelPrices(3607, 3602, 3)).toEqual([3602, 3604.5, 3607]);
  });

  it("is empty for a ladder the EA would refuse", () => {
    expect(gridLevelPrices(3602, 3607, 1)).toEqual([]);
  });
});

describe("checkGridMarginRequirement with a fixed lot", () => {
  const symbolMeta = { tickValue: 1, tickSize: 0.01, contractSize: 100 };

  it("estimates exactly lots x contract x price / leverage per level", () => {
    // 4 levels of 0.05 around 3600 at 1:100 = 4 x 0.05 x 100 x ~3604.5 / 100 = ~721
    // margin; 300% of that is ~2163, so 2000 free is refused and 2200 is not.
    const input = {
      rangeStart: 3602,
      rangeEnd: 3607,
      gridLevels: 4,
      outerSL: 3594,
      totalRiskPercent: 10,
      accountBalance: 10000,
      leverage: 100,
      symbolMeta,
      lotPerLevel: 0.05,
    };
    expect(checkGridMarginRequirement({ ...input, freeMargin: 2000 }).allowed).toBe(false);
    expect(checkGridMarginRequirement({ ...input, freeMargin: 2200 }).allowed).toBe(true);
  });
});

describe("checkGridModifyRisk on a tiered grid", () => {
  const legs = Array.from({ length: 9 }, (_, i) => ({ kind: "PENDING" as const, entryPrice: 3602 + (5 * i) / 8, volume: 0.05 }));
  const symbolMeta = { tickValue: 1, tickSize: 0.01 }; // 1 lot = 100 per 1.00, so 0.05 lot = 5 per 1.00

  it("measures a Half grid's wider stop against 50%, not the bridge-wide cap", () => {
    // SL 3597 -> 3594 on 9 x 0.05: 9 x 5 x 10.5 = 472.5 = 47.25% of 1000.
    const input = { legs, currentOuterSL: 3597, newOuterSL: 3594, symbolMeta, accountBalance: 1000 };
    expect(checkGridModifyRisk(input).allowed).toBe(false);
    expect(checkGridModifyRisk({ ...input, maxPercentOverride: 50 }).allowed).toBe(true);
  });

  it("still refuses a stop that would push a Half grid past 50%", () => {
    // SL 3590: 9 x 5 x 14.5 = 652.5 = 65.25%.
    const input = { legs, currentOuterSL: 3594, newOuterSL: 3590, symbolMeta, accountBalance: 1000, maxPercentOverride: 50 };
    expect(checkGridModifyRisk(input).allowed).toBe(false);
  });

  it("never lowers the ceiling below the bridge-wide cap", () => {
    const input = { legs: legs.slice(0, 1), currentOuterSL: 3601, newOuterSL: 3600, symbolMeta, accountBalance: 1000, maxPercentOverride: 1 };
    // One leg, 0.05 x 100 x 2 = 10 = 1% -- under the bridge cap whatever the override says.
    expect(checkGridModifyRisk(input).allowed).toBe(true);
  });
});
