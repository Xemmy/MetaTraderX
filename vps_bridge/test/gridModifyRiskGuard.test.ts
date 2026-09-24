import { describe, expect, it } from "vitest";
import { checkGridModifyRisk, type GridLeg } from "../src/risk/gridModifyRiskGuard";
import { config } from "../src/config";

// 1 unit of price distance = 1 USD per lot, so every figure below is
// |entry - stop| * volume and can be read straight off the leg list.
const meta = { tickValue: 1, tickSize: 1 };

const open = (entryPrice: number, volume: number): GridLeg => ({ kind: "OPEN", entryPrice, volume });
const pending = (entryPrice: number, volume: number): GridLeg => ({ kind: "PENDING", entryPrice, volume });

describe("checkGridModifyRisk", () => {
  it("sums open and pending legs together against the new shared stop", () => {
    // 2 filled at 100/98 and 3 resting at 96/94/92, all 1 lot, stop 90:
    // 10 + 8 + 6 + 4 + 2 = 30.
    const result = checkGridModifyRisk({
      legs: [open(100, 1), open(98, 1), pending(96, 1), pending(94, 1), pending(92, 1)],
      newOuterSL: 90,
      symbolMeta: meta,
      accountBalance: 10_000,
    });

    expect(result.projectedRiskUsd).toBeCloseTo(30, 6);
    expect(result.projectedRiskPercent).toBeCloseTo(0.3, 6);
    expect(result.allowed).toBe(true);
  });

  it("counts the ALREADY-OPEN legs, not just the resting ones", () => {
    // The whole reason this guard exists: a grid's stop is shared, so
    // widening it re-prices the fills too. Scoping to pendings would
    // understate this by exactly the filled portion.
    const legs = [open(100, 1), open(98, 1), pending(96, 1)];
    const withOpen = checkGridModifyRisk({ legs, newOuterSL: 90, symbolMeta: meta, accountBalance: 10_000 });
    const pendingOnly = checkGridModifyRisk({
      legs: legs.filter((leg) => leg.kind === "PENDING"),
      newOuterSL: 90,
      symbolMeta: meta,
      accountBalance: 10_000,
    });

    expect(pendingOnly.projectedRiskUsd).toBeCloseTo(6, 6);
    expect(withOpen.projectedRiskUsd).toBeCloseTo(24, 6);
    expect(withOpen.projectedRiskUsd).toBeGreaterThan(pendingOnly.projectedRiskUsd!);
  });

  it("rejects a widened stop whose combined risk clears the ceiling", () => {
    // 100 + 90 = 190 USD on a 1,000 balance is 19%, past any configured
    // ceiling (the cap is env-tunable, so this asserts against it rather
    // than pinning a number).
    const result = checkGridModifyRisk({
      legs: [open(200, 1), pending(190, 1)],
      currentOuterSL: 180,
      newOuterSL: 100,
      symbolMeta: meta,
      accountBalance: 1_000,
    });

    expect(result.projectedRiskPercent).toBeGreaterThan(config.risk.maxGridRiskPercent);
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("1 open and 1 pending");
  });

  it("would allow the same stop on a big enough account", () => {
    const result = checkGridModifyRisk({
      legs: [open(200, 1), pending(190, 1)],
      currentOuterSL: 180,
      newOuterSL: 100,
      symbolMeta: meta,
      accountBalance: 100_000,
    });
    expect(result.allowed).toBe(true);
  });

  it("still allows TIGHTENING a grid that is already over the cap", () => {
    // The grid is over the ceiling either way -- refusing the risk-reducing
    // edit would trap the trader in the exact position the guard exists to
    // prevent, so only increases are refused.
    const legs = [open(200, 1), pending(190, 1)];
    const tightened = checkGridModifyRisk({
      legs,
      currentOuterSL: 100, // 200 USD at risk today
      newOuterSL: 150, // 90 USD after -- still over the 15% of 500 cap
      symbolMeta: meta,
      accountBalance: 500,
    });

    expect(tightened.projectedRiskUsd!).toBeLessThan(tightened.currentRiskUsd!);
    expect(tightened.projectedRiskPercent!).toBeGreaterThan(config.risk.maxGridRiskPercent);
    expect(tightened.allowed).toBe(true);
  });

  it("treats an unknown current stop as an increase rather than assuming a reduction", () => {
    const result = checkGridModifyRisk({
      legs: [open(200, 1), pending(190, 1)],
      newOuterSL: 100,
      symbolMeta: meta,
      accountBalance: 1_000,
    });
    expect(result.allowed).toBe(false);
    expect(result.currentRiskUsd).toBeUndefined();
  });

  it("fails open when any input needed for the estimate is missing", () => {
    const legs = [open(200, 1), pending(190, 1)];
    const base = { legs, newOuterSL: 100, symbolMeta: meta, accountBalance: 1_000 };

    expect(checkGridModifyRisk({ ...base, legs: [] }).allowed).toBe(true);
    expect(checkGridModifyRisk({ ...base, symbolMeta: undefined }).allowed).toBe(true);
    expect(checkGridModifyRisk({ ...base, accountBalance: undefined }).allowed).toBe(true);
    expect(checkGridModifyRisk({ ...base, accountBalance: 0 }).allowed).toBe(true);
    expect(checkGridModifyRisk({ ...base, symbolMeta: { tickValue: 1, tickSize: 0 } }).allowed).toBe(true);
    expect(checkGridModifyRisk({ ...base, newOuterSL: 0 }).allowed).toBe(true);
  });

  it("ignores legs with no usable volume or entry price rather than counting them as zero-distance", () => {
    const result = checkGridModifyRisk({
      legs: [open(100, 1), open(0, 1), pending(96, 0)],
      newOuterSL: 90,
      symbolMeta: meta,
      accountBalance: 10_000,
    });
    expect(result.projectedRiskUsd).toBeCloseTo(10, 6);
  });

  it("scales by tick meta the same way the exposure engine does", () => {
    // tickValue 10 per tickSize 0.5 => 20 USD per lot per unit of price.
    const result = checkGridModifyRisk({
      legs: [pending(100, 2)],
      newOuterSL: 99,
      symbolMeta: { tickValue: 10, tickSize: 0.5 },
      accountBalance: 1_000_000,
    });
    expect(result.projectedRiskUsd).toBeCloseTo(40, 6);
  });

  it("compares a re-spacing against the legs as they were, not against themselves", () => {
    // Moving a resting BUY leg from 92 up to 99 (further from the stop at 90)
    // raises risk. Comparing the post-move legs to themselves would call it
    // "no increase" and let it through the cap.
    const before = [open(100, 1), pending(92, 1)];
    const after = [open(100, 1), pending(99, 1)];
    const cap = config.risk.maxGridRiskPercent;
    const balance = (19 / cap) * 100 - 1; // after-risk 19 lands just over the cap
    const result = checkGridModifyRisk({
      legs: after,
      currentLegs: before,
      currentOuterSL: 90,
      newOuterSL: 90,
      symbolMeta: meta,
      accountBalance: balance,
    });
    expect(result.allowed).toBe(false);
    expect(result.currentRiskUsd).toBeCloseTo(12, 6);
    expect(result.projectedRiskUsd).toBeCloseTo(19, 6);
  });

  it("lets a re-spacing that moves legs toward the stop through even over the cap", () => {
    const before = [open(100, 1), pending(99, 1)];
    const after = [open(100, 1), pending(92, 1)];
    const cap = config.risk.maxGridRiskPercent;
    const result = checkGridModifyRisk({
      legs: after,
      currentLegs: before,
      currentOuterSL: 90,
      newOuterSL: 90,
      symbolMeta: meta,
      accountBalance: (12 / cap) * 100 - 1,
    });
    expect(result.allowed).toBe(true);
  });
});
