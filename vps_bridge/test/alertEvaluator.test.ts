import { describe, expect, it } from "vitest";
import { buildAlertMessage, evaluateAlertRule, type AlertRuleState } from "../src/alerts/alertEvaluator";
import type { AlertRuleDefinition } from "../src/schemas/types";

/** Ported from android_app/test/alert_evaluator_test.dart when evaluation moved to the bridge. */
function rule(overrides: Partial<AlertRuleDefinition> = {}): AlertRuleDefinition {
  return {
    id: "r1",
    symbol: "EURUSD",
    kind: "priceCross",
    direction: "up",
    threshold: 100,
    enabled: true,
    oneShot: false,
    cooldownSeconds: 300,
    ...overrides,
  };
}

const fresh: AlertRuleState = { conditionMet: false };
const now = Date.UTC(2026, 7, 10, 12);
const minutes = (n: number) => n * 60_000;

describe("priceCross", () => {
  it("fires once on the crossing tick, not on every tick price stays past it", () => {
    const first = evaluateAlertRule(rule(), fresh, { price: 100.5 }, now);
    expect(first).toEqual({ conditionMet: true, fired: true });

    const second = evaluateAlertRule(rule(), { conditionMet: true, lastFiredAt: now }, { price: 100.6 }, now + 1000);
    expect(second?.fired).toBe(false);
  });

  it("re-arms only after the condition goes false again", () => {
    const armed: AlertRuleState = { conditionMet: true, lastFiredAt: now };
    expect(evaluateAlertRule(rule(), armed, { price: 100.2 }, now + minutes(10))?.fired).toBe(false);

    const below = evaluateAlertRule(rule(), armed, { price: 99 }, now + minutes(10));
    expect(below).toEqual({ conditionMet: false, fired: false });

    const again = evaluateAlertRule(rule(), { conditionMet: false, lastFiredAt: now }, { price: 100.1 }, now + minutes(10));
    expect(again?.fired).toBe(true);
  });

  it("cooldown blocks an immediate re-fire even across a genuine re-arm", () => {
    const outcome = evaluateAlertRule(rule(), { conditionMet: false, lastFiredAt: now }, { price: 101 }, now + minutes(1));
    expect(outcome).toEqual({ conditionMet: true, fired: false });
  });

  it("a disabled rule never fires even when the condition is met", () => {
    expect(evaluateAlertRule(rule({ enabled: false }), fresh, { price: 101 }, now)?.fired).toBe(false);
  });

  it("down direction crosses at or below the threshold", () => {
    expect(evaluateAlertRule(rule({ direction: "down" }), fresh, { price: 100 }, now)?.fired).toBe(true);
    expect(evaluateAlertRule(rule({ direction: "down" }), fresh, { price: 100.01 }, now)?.fired).toBe(false);
  });
});

describe("percentMove", () => {
  it("measures from the stored anchor, not the current price", () => {
    const r = rule({ kind: "percentMove", threshold: 1, anchorPrice: 200 });
    expect(evaluateAlertRule(r, fresh, { price: 201.9 }, now)?.fired).toBe(false);
    expect(evaluateAlertRule(r, fresh, { price: 202 }, now)?.fired).toBe(true);
  });

  it("down direction measures a fall from the anchor", () => {
    const r = rule({ kind: "percentMove", direction: "down", threshold: 1, anchorPrice: 200 });
    expect(evaluateAlertRule(r, fresh, { price: 198 }, now)?.fired).toBe(true);
    expect(evaluateAlertRule(r, fresh, { price: 202 }, now)?.fired).toBe(false);
  });

  it("a rule with no anchor never fires and never throws", () => {
    expect(evaluateAlertRule(rule({ kind: "percentMove", threshold: 1 }), fresh, { price: 500 }, now)).toEqual({
      conditionMet: false,
      fired: false,
    });
  });
});

describe("trendFlip", () => {
  it("fires on the transition, not on every candle of an ongoing trend", () => {
    const r = rule({ kind: "trendFlip" });
    expect(evaluateAlertRule(r, fresh, { regimeDirection: "UP" }, now)?.fired).toBe(true);
    expect(evaluateAlertRule(r, { conditionMet: true, lastFiredAt: now }, { regimeDirection: "UP" }, now + minutes(60))?.fired).toBe(false);
  });

  it("a missing direction (no reading yet) never satisfies the condition", () => {
    expect(evaluateAlertRule(rule({ kind: "trendFlip" }), fresh, {}, now)).toEqual({ conditionMet: false, fired: false });
  });

  it("flipping to the opposite direction does not satisfy a rule targeting the other", () => {
    expect(evaluateAlertRule(rule({ kind: "trendFlip", direction: "down" }), fresh, { regimeDirection: "UP" }, now)?.fired).toBe(false);
  });
});

describe("pnlThreshold", () => {
  it("fires when net P&L crosses the threshold, including a loss threshold", () => {
    expect(evaluateAlertRule(rule({ kind: "pnlThreshold", threshold: 50 }), fresh, { netPnl: 50 }, now)?.fired).toBe(true);
    const loss = rule({ kind: "pnlThreshold", direction: "down", threshold: -100 });
    expect(evaluateAlertRule(loss, fresh, { netPnl: -99 }, now)?.fired).toBe(false);
    expect(evaluateAlertRule(loss, fresh, { netPnl: -100 }, now)?.fired).toBe(true);
  });
});

describe("missing readings", () => {
  it("returns undefined when the frame doesn't carry the reading a rule needs", () => {
    expect(evaluateAlertRule(rule(), fresh, { regimeDirection: "UP" }, now)).toBeUndefined();
    expect(evaluateAlertRule(rule({ kind: "pnlThreshold" }), fresh, { price: 1 }, now)).toBeUndefined();
  });
});

describe("buildAlertMessage", () => {
  it("keeps the wording the app's local notifications used", () => {
    expect(buildAlertMessage(rule(), { price: 101 })).toBe("EURUSD crossed above 100.");
    expect(buildAlertMessage(rule({ kind: "pnlThreshold" }), { netPnl: 12.345 })).toBe("EURUSD net P&L reached 12.35.");
  });
});
