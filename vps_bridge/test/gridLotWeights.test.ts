import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";
import { gridLevelLots, lotWeightsByLevel } from "../src/risk/gridRiskGuard";

/**
 * DEPLOY_STRATEGY_X.lotWeights: the grid's lot split (50/50, 33/33/33,
 * front-loaded ...). The split re-shapes WHERE the risk budget goes, never
 * HOW MUCH -- these tests pin that invariant, since it is the one that keeps
 * a lot preset from quietly over-risking the account.
 */
describe("DEPLOY_STRATEGY_X lotWeights schema", () => {
  const base = {
    deployId: "d1",
    symbol: "EURUSD",
    direction: "BUY",
    rangeStart: 1.09,
    rangeEnd: 1.1,
    gridLevels: 3,
    outerSL: 1.08,
    totalRiskPercent: 2,
  };

  it("accepts a payload without lotWeights (legacy equal-risk split)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", base).valid).toBe(true);
  });

  it("accepts a positive weight per level", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotWeights: [50, 30, 20] }).valid).toBe(true);
  });

  it("rejects a zero or negative weight (a level with no lots is a smaller grid, not a weight)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotWeights: [1, 0, 1] }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotWeights: [1, -1, 1] }).valid).toBe(false);
  });

  it("rejects a weight above 100 (a usability ceiling on a relative share, not a safety one)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotWeights: [101, 1, 1] }).valid).toBe(false);
  });

  it("rejects a single weight (a split needs at least two levels)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotWeights: [1] }).valid).toBe(false);
  });

  it("rejects non-numeric weights", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_X", { ...base, lotWeights: ["1", "1", "1"] }).valid).toBe(false);
  });
});

describe("gridLevelLots", () => {
  // Money lost per 1.0 lot if that level stops out at outerSL; deeper
  // levels (nearer the stop) lose less per lot.
  const moneyPerLot = [100, 200, 300];
  const totalRisk = 600;
  const riskOf = (lots: number[]) => lots.reduce((sum, l, i) => sum + l * moneyPerLot[i], 0);

  it("without weights, gives every level the same money at risk (the legacy split)", () => {
    const lots = gridLevelLots(moneyPerLot, totalRisk)!;
    expect(lots.map((l, i) => l * moneyPerLot[i])).toEqual([200, 200, 200]);
  });

  it("with equal weights, gives every level the same lots (33/33/33)", () => {
    const lots = gridLevelLots(moneyPerLot, totalRisk, [1, 1, 1])!;
    expect(lots[0]).toBeCloseTo(lots[1]);
    expect(lots[1]).toBeCloseTo(lots[2]);
  });

  it("keeps the total money at risk equal to the budget whatever the weights", () => {
    for (const w of [[1, 1, 1], [50, 30, 20], [20, 30, 50], [1, 2, 3]]) {
      expect(riskOf(gridLevelLots(moneyPerLot, totalRisk, w)!)).toBeCloseTo(totalRisk);
    }
  });

  it("keeps the lot ratios equal to the weight ratios", () => {
    const lots = gridLevelLots(moneyPerLot, totalRisk, [50, 30, 20])!;
    expect(lots[0] / lots[2]).toBeCloseTo(50 / 20);
    expect(lots[1] / lots[2]).toBeCloseTo(30 / 20);
  });

  it("gives a level the EA would skip (outerSL on it) zero lots and re-spreads the budget", () => {
    const lots = gridLevelLots([0, 200, 300], totalRisk, [1, 1, 1])!;
    expect(lots[0]).toBe(0);
    expect(200 * lots[1] + 300 * lots[2]).toBeCloseTo(totalRisk);
  });

  it("refuses weights whose count doesn't match the ladder", () => {
    expect(gridLevelLots(moneyPerLot, totalRisk, [1, 1])).toBeUndefined();
  });
});

describe("lotWeightsByLevel", () => {
  it("reverses a BUY grid's weights (its nearest-market level is the top of the range)", () => {
    expect(lotWeightsByLevel([50, 30, 20], "BUY")).toEqual([20, 30, 50]);
  });

  it("keeps a SELL grid's weights (its nearest-market level is the bottom of the range)", () => {
    expect(lotWeightsByLevel([50, 30, 20], "SELL")).toEqual([50, 30, 20]);
  });
});

