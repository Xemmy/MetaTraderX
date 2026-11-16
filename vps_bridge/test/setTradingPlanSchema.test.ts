import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

/**
 * SET_TRADING_PLAN is stored and enforced by the bridge
 * (plan/tradingPlanStore.ts) and never forwarded to the EA. The bounds are
 * the point of this file: a limit may be mistyped tight, never so loose
 * that it silently stops being a limit.
 */
const base = { rules: {}, dayOffsetMinutes: 0, commitment: true };
const valid = (payload: unknown) => validatePayloadForType("SET_TRADING_PLAN", payload).valid;
const withRules = (rules: unknown) => ({ ...base, rules });

describe("SET_TRADING_PLAN envelope acceptance", () => {
  it("accepts the type on the signed envelope", () => {
    const envelope = { type: "SET_TRADING_PLAN", timestamp: 1_700_000_000_000, nonce: "abcdefgh1234", signature: "a".repeat(64), payload: base, accountId: "12345678" };
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  it("is not in relay.ts's forwardedToEa list", () => {
    expect(forwardedToEa).not.toContain("SET_TRADING_PLAN");
  });
});

describe("SET_TRADING_PLAN payload schema", () => {
  it("accepts a plan with no rules", () => {
    expect(valid(base)).toBe(true);
  });

  it("requires rules, dayOffsetMinutes and commitment", () => {
    expect(valid({ dayOffsetMinutes: 0, commitment: true })).toBe(false);
    expect(valid({ rules: {}, commitment: true })).toBe(false);
    expect(valid({ rules: {}, dayOffsetMinutes: 0 })).toBe(false);
  });

  it("accepts every rule at once", () => {
    expect(
      valid(
        withRules({
          dailyLossLimitPercent: 2,
          weeklyLossLimitPercent: 5,
          maxEntriesPerDay: 5,
          cooldown: { afterLosses: 2, minutes: 30 },
          tradingHours: { windows: [{ days: [1, 2, 3, 4, 5], start: 480, end: 1020 }] },
          maxRiskPerOrderPercent: 1,
          dayProfitLock: { targetPercent: 3, giveBackPercent: 50 },
        })
      )
    ).toBe(true);
  });

  it("bounds the daily loss limit to above 0 and at most 50", () => {
    expect(valid(withRules({ dailyLossLimitPercent: 0 }))).toBe(false);
    expect(valid(withRules({ dailyLossLimitPercent: 0.1 }))).toBe(true);
    expect(valid(withRules({ dailyLossLimitPercent: 50 }))).toBe(true);
    expect(valid(withRules({ dailyLossLimitPercent: 50.1 }))).toBe(false);
  });

  it("bounds the weekly loss limit to above 0 and at most 80", () => {
    expect(valid(withRules({ weeklyLossLimitPercent: 0 }))).toBe(false);
    expect(valid(withRules({ weeklyLossLimitPercent: 80 }))).toBe(true);
    expect(valid(withRules({ weeklyLossLimitPercent: 81 }))).toBe(false);
  });

  it("bounds entries per day to whole numbers 1..500", () => {
    expect(valid(withRules({ maxEntriesPerDay: 0 }))).toBe(false);
    expect(valid(withRules({ maxEntriesPerDay: 1 }))).toBe(true);
    expect(valid(withRules({ maxEntriesPerDay: 2.5 }))).toBe(false);
    expect(valid(withRules({ maxEntriesPerDay: 501 }))).toBe(false);
  });

  it("bounds the pause: 1..20 losses, 1..1440 minutes, both required", () => {
    expect(valid(withRules({ cooldown: { afterLosses: 1, minutes: 1 } }))).toBe(true);
    expect(valid(withRules({ cooldown: { afterLosses: 0, minutes: 30 } }))).toBe(false);
    expect(valid(withRules({ cooldown: { afterLosses: 21, minutes: 30 } }))).toBe(false);
    expect(valid(withRules({ cooldown: { afterLosses: 2, minutes: 1441 } }))).toBe(false);
    expect(valid(withRules({ cooldown: { afterLosses: 2 } }))).toBe(false);
  });

  it("bounds risk per order to above 0 and at most 20", () => {
    expect(valid(withRules({ maxRiskPerOrderPercent: 0 }))).toBe(false);
    expect(valid(withRules({ maxRiskPerOrderPercent: 20 }))).toBe(true);
    expect(valid(withRules({ maxRiskPerOrderPercent: 20.5 }))).toBe(false);
  });

  it("bounds the profit lock and makes the give-back optional", () => {
    expect(valid(withRules({ dayProfitLock: { targetPercent: 3 } }))).toBe(true);
    expect(valid(withRules({ dayProfitLock: { targetPercent: 0 } }))).toBe(false);
    expect(valid(withRules({ dayProfitLock: { targetPercent: 3, giveBackPercent: 0 } }))).toBe(false);
    expect(valid(withRules({ dayProfitLock: { targetPercent: 3, giveBackPercent: 101 } }))).toBe(false);
    expect(valid(withRules({ dayProfitLock: { giveBackPercent: 50 } }))).toBe(false);
  });

  it("bounds trading-hours windows", () => {
    const hours = (windows: unknown) => withRules({ tradingHours: { windows } });
    expect(valid(hours([]))).toBe(false);
    expect(valid(hours([{ days: [], start: 0, end: 60 }]))).toBe(false);
    expect(valid(hours([{ days: [7], start: 0, end: 60 }]))).toBe(false);
    expect(valid(hours([{ days: [1, 1], start: 0, end: 60 }]))).toBe(false);
    expect(valid(hours([{ days: [1], start: -1, end: 60 }]))).toBe(false);
    expect(valid(hours([{ days: [1], start: 0, end: 1441 }]))).toBe(false);
    expect(valid(hours([{ days: [0, 6], start: 0, end: 1440 }]))).toBe(true);
    expect(valid(hours(Array.from({ length: 15 }, () => ({ days: [1], start: 0, end: 60 }))))).toBe(false);
  });

  it("bounds the day boundary to real time zones", () => {
    expect(valid({ ...base, dayOffsetMinutes: -720 })).toBe(true);
    expect(valid({ ...base, dayOffsetMinutes: 840 })).toBe(true);
    expect(valid({ ...base, dayOffsetMinutes: 841 })).toBe(false);
    expect(valid({ ...base, dayOffsetMinutes: 30.5 })).toBe(false);
  });

  it("rejects an unknown rule or field -- a typo must not read as 'rule off'", () => {
    expect(valid(withRules({ dailyLossLimit: 2 }))).toBe(false);
    expect(valid({ ...base, force: true })).toBe(false);
  });
});
