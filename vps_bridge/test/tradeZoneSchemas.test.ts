import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

/**
 * Wire-level checks for the Zone commands. Geometry (stop beyond the far edge,
 * price outside the zone) is not expressible in JSON Schema and is covered in
 * tradeZoneGuard.test.ts.
 */
describe("DEPLOY_TRADE_ZONE schema", () => {
  const T = "DEPLOY_TRADE_ZONE";
  const base = {
    zoneId: "tz-1",
    symbol: "XAUUSD",
    direction: "BUY_ZONE",
    lowerPrice: 2310,
    upperPrice: 2320,
    stopLoss: 2307.5,
    takeProfit: 2345,
    totalRiskPercent: 1,
  };

  it("is forwarded to the EA (a missing entry ACKs green and never reaches MT5)", () => {
    expect(forwardedToEa).toContain("DEPLOY_TRADE_ZONE");
  });

  it("accepts the minimal payload and a fully specified one", () => {
    expect(validatePayloadForType(T, base).valid).toBe(true);
    expect(
      validatePayloadForType(T, { ...base, tranches: 5, reentries: 5, alert: true, approachPips: 20, expiresAt: 1_800_000_000_000, startPaused: true }).valid
    ).toBe(true);
  });

  it("requires a stop loss and a take profit (no order without a stop)", () => {
    const { stopLoss: _sl, ...noSl } = base;
    const { takeProfit: _tp, ...noTp } = base;
    expect(validatePayloadForType(T, noSl).valid).toBe(false);
    expect(validatePayloadForType(T, noTp).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, stopLoss: 0 }).valid).toBe(false);
  });

  it("caps totalRiskPercent at 20 and refuses 0", () => {
    expect(validatePayloadForType(T, { ...base, totalRiskPercent: 20 }).valid).toBe(true);
    expect(validatePayloadForType(T, { ...base, totalRiskPercent: 20.01 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, totalRiskPercent: 0 }).valid).toBe(false);
  });

  it("bounds tranches to 1..5 and reentries to 0..5", () => {
    expect(validatePayloadForType(T, { ...base, tranches: 0 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, tranches: 6 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, tranches: 1.5 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, reentries: 0 }).valid).toBe(true);
    expect(validatePayloadForType(T, { ...base, reentries: 6 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, reentries: -1 }).valid).toBe(false);
  });

  it("requires the tz- prefix so a zoneId can never equal a grid deployId", () => {
    expect(validatePayloadForType(T, { ...base, zoneId: "grid-1" }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, zoneId: "tz-" }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, zoneId: `tz-${"a".repeat(62)}` }).valid).toBe(false);
  });

  it("rejects an unknown direction, a trigger field (limit-only) and extra fields", () => {
    expect(validatePayloadForType(T, { ...base, direction: "BUY" }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, trigger: "TOUCH" }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, extra: 1 }).valid).toBe(false);
  });
});

describe.each(["PAUSE_TRADE_ZONE", "RESUME_TRADE_ZONE", "REMOVE_TRADE_ZONE"] as const)("%s schema", (T) => {
  it("is forwarded to the EA", () => {
    expect(forwardedToEa).toContain(T);
  });

  it("needs a well-formed zoneId and nothing else", () => {
    expect(validatePayloadForType(T, { zoneId: "tz-1" }).valid).toBe(true);
    expect(validatePayloadForType(T, {}).valid).toBe(false);
    expect(validatePayloadForType(T, { zoneId: "x" }).valid).toBe(false);
    expect(validatePayloadForType(T, { zoneId: "tz-1", other: true }).valid).toBe(false);
  });
});

describe("REMOVE_TRADE_ZONE closePositions", () => {
  it("is an optional boolean (default: never close what the trader did not ask to close)", () => {
    expect(validatePayloadForType("REMOVE_TRADE_ZONE", { zoneId: "tz-1", closePositions: true }).valid).toBe(true);
    expect(validatePayloadForType("REMOVE_TRADE_ZONE", { zoneId: "tz-1", closePositions: "yes" }).valid).toBe(false);
  });
});
