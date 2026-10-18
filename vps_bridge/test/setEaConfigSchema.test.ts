import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const ok = (rescue: Record<string, unknown>, extra: Record<string, unknown> = {}) =>
  validatePayloadForType("SET_EA_CONFIG", { rescue, ...extra }).valid;

describe("SET_EA_CONFIG", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "SET_EA_CONFIG",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { rescue: { maxLossMoney: 25 } },
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    // A MessageType can be added, validated and still silently dropped if it
    // never reaches forwardedToEa -- tsc cannot see that.
    expect(forwardedToEa).toContain("SET_EA_CONFIG");
  });

  it("requires a rescue object", () => {
    expect(validatePayloadForType("SET_EA_CONFIG", {}).valid).toBe(false);
    expect(ok({ maxLossMoney: 25 })).toBe(true);
  });

  it("rejects an empty update", () => {
    // EA_CONFIG is already broadcast on connect, so nothing needs to request
    // it this way -- an empty rescue object is a mistake, not a no-op read.
    expect(ok({})).toBe(false);
  });

  it("takes each settable field on its own -- a partial update is the normal case", () => {
    for (const [key, value] of Object.entries({
      maxConcurrent: 5,
      defaultHedgeRatio: 0.5,
      defaultHedgeSlDistance: 20,
      defaultHarvest: 30,
      defaultHarvestGiveBackPct: 35,
      defaultDeleverage: true,
      defaultDeleverageReinvestPct: 80,
      rehedgeUsd: 10,
      maxCyclesCeiling: 8,
      maxHedgesCeiling: 12,
      maxLossMoney: 25,
    })) {
      expect(ok({ [key]: value }), `${key} should be independently settable`).toBe(true);
    }
  });

  // The five omissions below are safety properties enforced by the SHAPE of
  // the message rather than by validation logic. additionalProperties: false
  // is what makes each of them unrepresentable.
  it("REFUSES magicOffset -- changing it at runtime orphans live hedge legs", () => {
    // Open hedges carry magics derived from it. Move it and IsRescueMagic
    // stops recognising them: the banking path misses its own fills and
    // nothing will ever harvest or flatten those legs, which still carry
    // stops. This is the one that must never become settable.
    expect(ok({ magicOffset: 1_800_000 })).toBe(false);
    expect(ok({ maxLossMoney: 25, magicOffset: 1_800_000 })).toBe(false);
  });

  it("refuses adoptForeignMagic -- it would widen bulk Hedge All onto another EA's positions", () => {
    expect(ok({ adoptForeignMagic: true })).toBe(false);
  });

  it("refuses minSlSpreadMult -- it is the guard added after the live INVALID_STOPS incident", () => {
    expect(ok({ minSlSpreadMult: 1 })).toBe(false);
  });

  it("refuses maxMarginFraction -- widening G9 leaves the hedge naked on a margin call", () => {
    expect(ok({ maxMarginFraction: 0.95 })).toBe(false);
  });

  it("refuses the submit/close plumbing timeouts", () => {
    expect(ok({ submitTimeoutMs: 60_000 })).toBe(false);
    expect(ok({ closeTimeoutSec: 600 })).toBe(false);
    expect(ok({ maxFailedSubmits: 99 })).toBe(false);
  });

  it("caps hedgeRatio at 1.0, so a hedge can never exceed the position it protects", () => {
    expect(ok({ defaultHedgeRatio: 1 })).toBe(true);
    expect(ok({ defaultHedgeRatio: 1.01 })).toBe(false);
    expect(ok({ defaultHedgeRatio: 0 })).toBe(false);
  });

  it("caps maxCyclesCeiling at 20, matching what a RESCUE_HEDGE arm can express", () => {
    // rescueHedge.schema.ts bounds maxCycles at 20. A ceiling above that
    // would be a knob with no reachable effect.
    expect(ok({ maxCyclesCeiling: 20 })).toBe(true);
    expect(ok({ maxCyclesCeiling: 21 })).toBe(false);
    expect(ok({ maxCyclesCeiling: 0 })).toBe(false);
  });

  it("bounds maxConcurrent to whole positive slots", () => {
    expect(ok({ maxConcurrent: 1 })).toBe(true);
    expect(ok({ maxConcurrent: 1000 })).toBe(true);
    expect(ok({ maxConcurrent: 0 })).toBe(false);
    expect(ok({ maxConcurrent: 1001 })).toBe(false);
    expect(ok({ maxConcurrent: 1.5 })).toBe(false);
  });

  it("bounds maxHedgesCeiling", () => {
    expect(ok({ maxHedgesCeiling: 50 })).toBe(true);
    expect(ok({ maxHedgesCeiling: 51 })).toBe(false);
    expect(ok({ maxHedgesCeiling: 0 })).toBe(false);
  });

  it("allows a maxLossMoney of 0, meaning no automatic abort", () => {
    expect(ok({ maxLossMoney: 0 })).toBe(true);
    expect(ok({ maxLossMoney: 500 })).toBe(true);
    expect(ok({ maxLossMoney: -1 })).toBe(false);
  });

  it("requires non-zero distances -- a zero stop or re-hedge distance is meaningless", () => {
    expect(ok({ defaultHedgeSlDistance: 0 })).toBe(false);
    expect(ok({ defaultHedgeSlDistance: -15 })).toBe(false);
    expect(ok({ rehedgeUsd: 0 })).toBe(false);
    expect(ok({ rehedgeUsd: -7.5 })).toBe(false);
  });

  it("accepts an optional requestId, which the answering EA_CONFIG echoes", () => {
    expect(ok({ maxLossMoney: 25 }, { requestId: "req-1" })).toBe(true);
    expect(ok({ maxLossMoney: 25 }, { requestId: "" })).toBe(false);
  });

  it("rejects unknown properties at both levels", () => {
    expect(ok({ martingale: true })).toBe(false);
    expect(ok({ maxLossMoney: 25 }, { grid: { levels: 5 } })).toBe(false);
  });

  it("bounds defaultHarvestGiveBackPct to (0, 100]", () => {
    expect(ok({ defaultHarvestGiveBackPct: 35 })).toBe(true);
    expect(ok({ defaultHarvestGiveBackPct: 100 })).toBe(true);
    // 0 disables the ratchet, expressed by omitting the field (see
    // defaultHarvest), so 0 itself is not a valid explicit value.
    expect(ok({ defaultHarvestGiveBackPct: 0 })).toBe(false);
    expect(ok({ defaultHarvestGiveBackPct: 101 })).toBe(false);
    expect(ok({ defaultHarvestGiveBackPct: -1 })).toBe(false);
  });

  it("accepts defaultDeleverage as a boolean and rejects a non-boolean", () => {
    expect(ok({ defaultDeleverage: true })).toBe(true);
    expect(ok({ defaultDeleverage: false })).toBe(true);
    expect(ok({ defaultDeleverage: "true" })).toBe(false);
    expect(ok({ defaultDeleverage: 1 })).toBe(false);
  });

  it("bounds defaultDeleverageReinvestPct to [0, 95] -- matching RESCUE_HEDGE's own deleverageReinvestPct cap", () => {
    // Never 100: the same reasoning ProfitCycle.mqh caps its reinvestment
    // ratio at 0.95 for -- a cycle that spends everything it earns never
    // banks anything.
    expect(ok({ defaultDeleverageReinvestPct: 0 })).toBe(true);
    expect(ok({ defaultDeleverageReinvestPct: 80 })).toBe(true);
    expect(ok({ defaultDeleverageReinvestPct: 95 })).toBe(true);
    expect(ok({ defaultDeleverageReinvestPct: 96 })).toBe(false);
    expect(ok({ defaultDeleverageReinvestPct: 100 })).toBe(false);
    expect(ok({ defaultDeleverageReinvestPct: -1 })).toBe(false);
  });

  it("accepts all three ratchet/deleveraging fields together", () => {
    expect(
      ok({
        defaultHarvest: 25,
        defaultHarvestGiveBackPct: 35,
        defaultDeleverage: true,
        defaultDeleverageReinvestPct: 80,
      }),
    ).toBe(true);
  });
});

describe("SET_EA_CONFIG killSwitch", () => {
  const killSwitchOk = (killSwitch: Record<string, unknown>) =>
    validatePayloadForType("SET_EA_CONFIG", { killSwitch }).valid;

  it("is accepted on its own, with no rescue object present", () => {
    expect(killSwitchOk({ maxDrawdownPercent: 15 })).toBe(true);
  });

  it("rejects an update with neither rescue nor killSwitch", () => {
    expect(validatePayloadForType("SET_EA_CONFIG", {}).valid).toBe(false);
    expect(validatePayloadForType("SET_EA_CONFIG", { requestId: "req-1" }).valid).toBe(false);
  });

  it("accepts rescue and killSwitch together in one write", () => {
    expect(
      validatePayloadForType("SET_EA_CONFIG", {
        rescue: { maxLossMoney: 25 },
        killSwitch: { preferHedgeOnTrip: false },
      }).valid,
    ).toBe(true);
  });

  it("rejects an empty killSwitch object", () => {
    expect(killSwitchOk({})).toBe(false);
  });

  it("bounds maxDrawdownPercent to [0, 99], matching the EA's kMinDrawdownPercent/kMaxDrawdownPercentCeiling", () => {
    expect(killSwitchOk({ maxDrawdownPercent: 1 })).toBe(true);
    expect(killSwitchOk({ maxDrawdownPercent: 80 })).toBe(true);
    expect(killSwitchOk({ maxDrawdownPercent: 99 })).toBe(true);
    expect(killSwitchOk({ maxDrawdownPercent: -0.5 })).toBe(false);
    expect(killSwitchOk({ maxDrawdownPercent: 100 })).toBe(false);
  });

  it("accepts 0, meaning the kill-switch is disabled", () => {
    // The "0 = ignore" convention this plan follows -- see
    // drawdownGuard.ts/strategyRecommender.ts for how 0 is honoured as a
    // real disabled state rather than discarded.
    expect(killSwitchOk({ maxDrawdownPercent: 0 })).toBe(true);
  });

  it("does not itself reject the (0, 1) gap -- the EA's own clamp special-cases exactly 0 as disabled and rounds anything else in that gap up to 1", () => {
    // schemas/setEaConfig.schema.ts's own comment: "a schema is advice to a
    // well-behaved client, not a safety boundary" -- the EA remains the
    // final authority on the true "0 or 1-99" domain.
    expect(killSwitchOk({ maxDrawdownPercent: 0.5 })).toBe(true);
  });

  it("accepts preferHedgeOnTrip as a boolean and rejects a non-boolean", () => {
    expect(killSwitchOk({ preferHedgeOnTrip: true })).toBe(true);
    expect(killSwitchOk({ preferHedgeOnTrip: false })).toBe(true);
    expect(killSwitchOk({ preferHedgeOnTrip: "true" })).toBe(false);
  });

  it("rejects unknown properties inside killSwitch", () => {
    expect(killSwitchOk({ maxConcurrent: 5 })).toBe(false);
  });
});

describe("SET_EA_CONFIG gridBreakeven", () => {
  const gridBreakevenOk = (gridBreakeven: Record<string, unknown>) =>
    validatePayloadForType("SET_EA_CONFIG", { gridBreakeven }).valid;

  it("is accepted on its own, with no rescue or killSwitch object present", () => {
    expect(gridBreakevenOk({ enabled: true })).toBe(true);
  });

  it("accepts all three groups together in one write", () => {
    expect(
      validatePayloadForType("SET_EA_CONFIG", {
        rescue: { maxLossMoney: 25 },
        killSwitch: { preferHedgeOnTrip: false },
        gridBreakeven: { enabled: true, triggerPoints: 200 },
      }).valid,
    ).toBe(true);
  });

  it("rejects an empty gridBreakeven object", () => {
    expect(gridBreakevenOk({})).toBe(false);
  });

  it("takes each settable field on its own", () => {
    for (const [key, value] of Object.entries({
      enabled: true,
      triggerPoints: 200,
      triggerMoney: 15,
    })) {
      expect(gridBreakevenOk({ [key]: value }), `${key} should be independently settable`).toBe(true);
    }
  });

  it("accepts enabled as a boolean and rejects a non-boolean", () => {
    expect(gridBreakevenOk({ enabled: true })).toBe(true);
    expect(gridBreakevenOk({ enabled: false })).toBe(true);
    expect(gridBreakevenOk({ enabled: "true" })).toBe(false);
    expect(gridBreakevenOk({ enabled: 1 })).toBe(false);
  });

  it("bounds triggerPoints to [0, 1000000], matching the EA's kGridBEMinTrigger/kGridBEMaxTriggerPoints", () => {
    // 0 is explicitly allowed and means "this trigger is off" -- it is not a
    // degenerate value to reject.
    expect(gridBreakevenOk({ triggerPoints: 0 })).toBe(true);
    expect(gridBreakevenOk({ triggerPoints: 200 })).toBe(true);
    expect(gridBreakevenOk({ triggerPoints: 1000000 })).toBe(true);
    expect(gridBreakevenOk({ triggerPoints: -1 })).toBe(false);
    expect(gridBreakevenOk({ triggerPoints: 1000001 })).toBe(false);
  });

  it("bounds triggerMoney to [0, 1000000], matching kGridBEMinTrigger/kGridBEMaxTriggerMoney", () => {
    expect(gridBreakevenOk({ triggerMoney: 0 })).toBe(true);
    expect(gridBreakevenOk({ triggerMoney: 15.5 })).toBe(true);
    expect(gridBreakevenOk({ triggerMoney: 1000000 })).toBe(true);
    expect(gridBreakevenOk({ triggerMoney: -0.01 })).toBe(false);
    expect(gridBreakevenOk({ triggerMoney: 1000001 })).toBe(false);
  });

  it("allows enabled with both triggers at 0 -- the EA reports it as arming nothing rather than the schema refusing it", () => {
    // A schema rejection here would make the state unreachable over the wire,
    // and the trader would have no way to see WHY. The EA accepts it and says
    // so in EA_CONFIG's notes instead.
    expect(gridBreakevenOk({ enabled: true, triggerPoints: 0, triggerMoney: 0 })).toBe(true);
  });

  it("rejects unknown properties inside gridBreakeven", () => {
    expect(gridBreakevenOk({ maxConcurrent: 5 })).toBe(false);
    expect(gridBreakevenOk({ triggerPips: 20 })).toBe(false);
  });
});

const basketScopeOk = (basketScope: Record<string, unknown>) =>
  validatePayloadForType("SET_EA_CONFIG", { basketScope }).valid;

describe("SET_EA_CONFIG basketScope", () => {
  it("stands alone -- no rescue object required", () => {
    // The whole point of the group: widening basket control is edited from its
    // own Settings section, with no rescue tuning staged alongside it.
    expect(basketScopeOk({ includeManual: true })).toBe(true);
    expect(basketScopeOk({ includeForeign: false })).toBe(true);
    expect(basketScopeOk({ includeManual: true, includeForeign: true })).toBe(true);
  });

  it("rejects an empty basketScope object", () => {
    expect(basketScopeOk({})).toBe(false);
  });

  it("requires booleans, not truthy stand-ins", () => {
    expect(basketScopeOk({ includeManual: 1 })).toBe(false);
    expect(basketScopeOk({ includeManual: "true" })).toBe(false);
  });

  it("rejects unknown properties inside basketScope", () => {
    // Notably `magicBase` and anything else that would let a client redefine
    // ownership itself rather than merely widen what commands may reach.
    expect(basketScopeOk({ includeAll: true })).toBe(false);
    expect(basketScopeOk({ magicBase: 900000 })).toBe(false);
  });

  it("does not itself refuse foreign-without-manual -- the EA enforces that", () => {
    // Deliberately representable on the wire: the EA refuses the combination
    // and says so in EA_CONFIG's notes, which is visible to the trader. A
    // schema rejection would surface as a generic INVALID_PAYLOAD instead.
    expect(basketScopeOk({ includeForeign: true })).toBe(true);
    expect(basketScopeOk({ includeManual: false, includeForeign: true })).toBe(true);
  });
});

const globalBreakevenOk = (globalBreakeven: Record<string, unknown>) =>
  validatePayloadForType("SET_EA_CONFIG", { globalBreakeven }).valid;

describe("SET_EA_CONFIG globalBreakeven", () => {
  it("stands alone, and takes a positive threshold", () => {
    expect(globalBreakevenOk({ thresholdMoney: 50 })).toBe(true);
    expect(globalBreakevenOk({ thresholdMoney: 0.01 })).toBe(true);
    expect(globalBreakevenOk({ thresholdMoney: 1000000 })).toBe(true);
  });

  it("rejects a zero or negative threshold", () => {
    // Unlike the grid triggers, 0 is not "off" here: it would arm the sweep
    // permanently, including while the basket is down.
    expect(globalBreakevenOk({ thresholdMoney: 0 })).toBe(false);
    expect(globalBreakevenOk({ thresholdMoney: -1 })).toBe(false);
    expect(globalBreakevenOk({ thresholdMoney: 1000001 })).toBe(false);
  });

  it("rejects an empty object and unknown properties", () => {
    expect(globalBreakevenOk({})).toBe(false);
    // `enabled` lives on SET_GLOBAL_BREAKEVEN, not here -- two switches for one
    // feature is how they drift apart.
    expect(globalBreakevenOk({ enabled: true })).toBe(false);
  });

  it("can be sent in the same envelope as basketScope", () => {
    // The Settings section edits both together and settles on one requestId.
    expect(
      validatePayloadForType("SET_EA_CONFIG", {
        requestId: "bscope-1",
        basketScope: { includeManual: true },
        globalBreakeven: { thresholdMoney: 25 },
      }).valid,
    ).toBe(true);
  });
});

const manualRiskGuardOk = (manualRiskGuard: Record<string, unknown>) =>
  validatePayloadForType("SET_EA_CONFIG", { manualRiskGuard }).valid;

describe("SET_EA_CONFIG manualRiskGuard", () => {
  it("stands alone, and takes each field on its own", () => {
    expect(manualRiskGuardOk({ enabled: true })).toBe(true);
    expect(manualRiskGuardOk({ riskPercent: 1 })).toBe(true);
    expect(manualRiskGuardOk({ enabled: false, riskPercent: 2.5 })).toBe(true);
  });

  it("bounds riskPercent to [0.01, 100]", () => {
    expect(manualRiskGuardOk({ riskPercent: 0.01 })).toBe(true);
    expect(manualRiskGuardOk({ riskPercent: 25 })).toBe(true);
    expect(manualRiskGuardOk({ riskPercent: 100 })).toBe(true);
    expect(manualRiskGuardOk({ riskPercent: 0.009 })).toBe(false);
    expect(manualRiskGuardOk({ riskPercent: 0 })).toBe(false);
    expect(manualRiskGuardOk({ riskPercent: 100.01 })).toBe(false);
  });

  it("takes a boolean virtual switch, alone or with the rest", () => {
    expect(manualRiskGuardOk({ virtual: true })).toBe(true);
    expect(manualRiskGuardOk({ enabled: true, riskPercent: 1, virtual: false })).toBe(true);
    expect(manualRiskGuardOk({ virtual: "true" })).toBe(false);
    expect(manualRiskGuardOk({ virtual: 1 })).toBe(false);
  });

  it("rejects an empty object and unknown properties", () => {
    expect(manualRiskGuardOk({})).toBe(false);
    // No per-symbol override and no TP: the guard writes one stop per group
    // and nothing else, by the shape of the message.
    expect(manualRiskGuardOk({ enabled: true, takeProfit: 10 })).toBe(false);
    expect(manualRiskGuardOk({ enabled: true, symbol: "XAUUSD" })).toBe(false);
  });

  it("can travel with other groups in one envelope", () => {
    expect(
      validatePayloadForType("SET_EA_CONFIG", {
        requestId: "mrg-1",
        manualRiskGuard: { enabled: true, riskPercent: 1 },
        killSwitch: { maxDrawdownPercent: 50 },
      }).valid,
    ).toBe(true);
  });
});

const manualTpGuardOk = (manualTpGuard: Record<string, unknown>) =>
  validatePayloadForType("SET_EA_CONFIG", { manualTpGuard }).valid;

describe("SET_EA_CONFIG manualTpGuard", () => {
  it("stands alone, and takes each field on its own", () => {
    expect(manualTpGuardOk({ enabled: true })).toBe(true);
    expect(manualTpGuardOk({ mode: "PIPS" })).toBe(true);
    expect(manualTpGuardOk({ mode: "MONEY", money: 25 })).toBe(true);
    expect(manualTpGuardOk({ enabled: true, mode: "PIPS", pips: 20, money: 10 })).toBe(true);
  });

  it("takes a boolean virtual switch, alone or with the rest", () => {
    expect(manualTpGuardOk({ virtual: true })).toBe(true);
    expect(manualTpGuardOk({ enabled: true, mode: "PIPS", pips: 20, virtual: false })).toBe(true);
    expect(manualTpGuardOk({ virtual: "yes" })).toBe(false);
    expect(manualTpGuardOk({ virtual: null })).toBe(false);
  });

  it("accepts only the two modes", () => {
    expect(manualTpGuardOk({ mode: "PERCENT" })).toBe(false);
    expect(manualTpGuardOk({ mode: "pips" })).toBe(false);
  });

  it("bounds pips to [0.1, 10000] -- a usability ceiling, not a safety one", () => {
    expect(manualTpGuardOk({ pips: 0.1 })).toBe(true);
    expect(manualTpGuardOk({ pips: 10000 })).toBe(true);
    expect(manualTpGuardOk({ pips: 0.09 })).toBe(false);
    expect(manualTpGuardOk({ pips: 0 })).toBe(false);
    expect(manualTpGuardOk({ pips: 10000.1 })).toBe(false);
  });

  it("bounds money to [0.01, 1000000]", () => {
    expect(manualTpGuardOk({ money: 0.01 })).toBe(true);
    expect(manualTpGuardOk({ money: 1000000 })).toBe(true);
    expect(manualTpGuardOk({ money: 0 })).toBe(false);
    expect(manualTpGuardOk({ money: -5 })).toBe(false);
    expect(manualTpGuardOk({ money: 1000000.01 })).toBe(false);
  });

  it("rejects an empty object and unknown properties", () => {
    expect(manualTpGuardOk({})).toBe(false);
    // TP-only by the shape of the message: no stop loss rides along.
    expect(manualTpGuardOk({ enabled: true, sl: 10 })).toBe(false);
    expect(manualTpGuardOk({ enabled: true, symbol: "XAUUSD" })).toBe(false);
  });

  it("can travel with the risk guard in one envelope", () => {
    expect(
      validatePayloadForType("SET_EA_CONFIG", {
        requestId: "mtg-1",
        manualRiskGuard: { enabled: true, riskPercent: 1 },
        manualTpGuard: { enabled: true, mode: "MONEY", money: 50 },
      }).valid,
    ).toBe(true);
  });
});

const virtualSlTpOk = (virtualSlTp: Record<string, unknown>) =>
  validatePayloadForType("SET_EA_CONFIG", { virtualSlTp }).valid;

describe("SET_EA_CONFIG virtualSlTp", () => {
  it("stands alone with just the switch, either way", () => {
    expect(virtualSlTpOk({ enabled: true })).toBe(true);
    expect(virtualSlTpOk({ enabled: false })).toBe(true);
  });

  it("only takes a real boolean for the switch", () => {
    expect(virtualSlTpOk({ enabled: "true" })).toBe(false);
    expect(virtualSlTpOk({ enabled: 1 })).toBe(false);
    expect(virtualSlTpOk({ enabled: null })).toBe(false);
  });

  it("rejects an empty object and unknown properties", () => {
    expect(virtualSlTpOk({})).toBe(false);
    // No level rides on this message: levels are set by MODIFY_SL_TP / EXECUTE_ORDER.
    expect(virtualSlTpOk({ enabled: true, sl: 10 })).toBe(false);
    expect(virtualSlTpOk({ enabled: true, scope: "ALL" })).toBe(false);
  });

  it("can travel with the manual guards in one envelope", () => {
    expect(
      validatePayloadForType("SET_EA_CONFIG", {
        requestId: "vsl-1",
        manualRiskGuard: { enabled: true, riskPercent: 1 },
        manualTpGuard: { enabled: true, mode: "PIPS", pips: 20 },
        virtualSlTp: { enabled: true },
      }).valid,
    ).toBe(true);
  });
});

const globalBreakevenTrailOk = (globalBreakevenTrail: Record<string, unknown>) =>
  validatePayloadForType("SET_EA_CONFIG", { globalBreakevenTrail }).valid;

describe("SET_EA_CONFIG globalBreakevenTrail", () => {
  it("stands alone, and takes each field on its own", () => {
    expect(globalBreakevenTrailOk({ enabled: true })).toBe(true);
    expect(globalBreakevenTrailOk({ stepPips: 5 })).toBe(true);
    expect(globalBreakevenTrailOk({ distancePips: 10 })).toBe(true);
    expect(globalBreakevenTrailOk({ coverage: "HALF" })).toBe(true);
    expect(
      globalBreakevenTrailOk({ enabled: false, stepPips: 2.5, distancePips: 0, coverage: "ALL" }),
    ).toBe(true);
  });

  it("bounds stepPips to (0, 1000], the same as SET_GLOBAL_BREAKEVEN_TRAIL", () => {
    expect(globalBreakevenTrailOk({ stepPips: 0.1 })).toBe(true);
    expect(globalBreakevenTrailOk({ stepPips: 1000 })).toBe(true);
    // A step of 0 would collapse the throttle to "every sweep, any
    // improvement" -- the hyperactive churn the step exists to prevent.
    expect(globalBreakevenTrailOk({ stepPips: 0 })).toBe(false);
    expect(globalBreakevenTrailOk({ stepPips: -1 })).toBe(false);
    expect(globalBreakevenTrailOk({ stepPips: 1000.01 })).toBe(false);
  });

  it("bounds distancePips to [0, 10000] -- 0 is the original tight trail, 10000 a usability ceiling", () => {
    expect(globalBreakevenTrailOk({ distancePips: 0 })).toBe(true);
    expect(globalBreakevenTrailOk({ distancePips: 10000 })).toBe(true);
    expect(globalBreakevenTrailOk({ distancePips: -0.1 })).toBe(false);
    expect(globalBreakevenTrailOk({ distancePips: 10000.1 })).toBe(false);
  });

  it("accepts only the two coverage rules the EA implements", () => {
    expect(globalBreakevenTrailOk({ coverage: "QUARTER" })).toBe(false);
    expect(globalBreakevenTrailOk({ coverage: "half" })).toBe(false);
  });

  it("rejects an empty object and unknown properties", () => {
    expect(globalBreakevenTrailOk({})).toBe(false);
    // The base lock's threshold stays in `globalBreakeven`, so one field
    // never has two homes to drift between.
    expect(globalBreakevenTrailOk({ enabled: true, thresholdMoney: 50 })).toBe(false);
    expect(globalBreakevenTrailOk({ enabled: true, symbol: "XAUUSD" })).toBe(false);
  });

  it("can travel with the breakeven threshold in one envelope", () => {
    expect(
      validatePayloadForType("SET_EA_CONFIG", {
        requestId: "bet-1",
        globalBreakeven: { thresholdMoney: 25 },
        globalBreakevenTrail: { enabled: true, stepPips: 5, distancePips: 15, coverage: "HALF" },
      }).valid,
    ).toBe(true);
  });
});

const reversalGuardOk = (reversalGuard: Record<string, unknown>) =>
  validatePayloadForType("SET_EA_CONFIG", { reversalGuard }).valid;

describe("SET_EA_CONFIG reversalGuard", () => {
  it("accepts any single field on its own", () => {
    expect(reversalGuardOk({ enabled: true })).toBe(true);
    expect(reversalGuardOk({ armMoney: 25 })).toBe(true);
    expect(reversalGuardOk({ givebackPercent: 40 })).toBe(true);
    expect(reversalGuardOk({ lockMoney: 0 })).toBe(true);
    expect(reversalGuardOk({ candleSignal: false })).toBe(true);
    expect(reversalGuardOk({ timeframe: "M5" })).toBe(true);
    expect(reversalGuardOk({ minBodyPoints: 30 })).toBe(true);
  });

  it("is a group of its own -- satisfies the at-least-one-group rule", () => {
    expect(validatePayloadForType("SET_EA_CONFIG", { reversalGuard: { enabled: false } }).valid).toBe(true);
  });

  it("rejects an empty group, unknown fields and out-of-range values", () => {
    expect(reversalGuardOk({})).toBe(false);
    expect(reversalGuardOk({ peakMoney: 10 })).toBe(false);
    expect(reversalGuardOk({ armMoney: 0 })).toBe(false);
    expect(reversalGuardOk({ givebackPercent: 2 })).toBe(false);
    expect(reversalGuardOk({ givebackPercent: 100 })).toBe(false);
    expect(reversalGuardOk({ lockMoney: -1 })).toBe(false);
    expect(reversalGuardOk({ minBodyPoints: -5 })).toBe(false);
  });

  it("only offers small timeframes -- the point is to react close to the turn", () => {
    expect(reversalGuardOk({ timeframe: "M15" })).toBe(true);
    expect(reversalGuardOk({ timeframe: "H1" })).toBe(false);
  });
});
