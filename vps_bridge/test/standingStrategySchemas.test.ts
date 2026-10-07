import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

/**
 * Wire-level boundary checks for the standing Strategy N (Night Scalp) and
 * Strategy S (Swing) deploys and STOP_STRATEGY_DEPLOY, upstream of
 * gridRiskGuard.ts's account-risk ceiling and the EA's own re-validation.
 */
describe("DEPLOY_STRATEGY_N_NIGHT_SCALP schema", () => {
  const T = "DEPLOY_STRATEGY_N_NIGHT_SCALP";
  const base = { deployId: "n1", symbol: "EURUSD", totalRiskPercent: 0.5 };

  it("is forwarded to the EA (a missing entry ACKs green and never reaches MT5)", () => {
    expect(forwardedToEa).toContain("DEPLOY_STRATEGY_N_NIGHT_SCALP");
  });

  it("accepts the minimal payload and a fully specified one", () => {
    expect(validatePayloadForType(T, base).valid).toBe(true);
    expect(
      validatePayloadForType(T, {
        ...base,
        timeframe: "M5",
        sessionStartHourGmt: 21,
        sessionEndHourGmt: 2,
        maxSpreadPips: 1.5,
        takeProfitPips: 6,
        stopLossAtrMult: 2,
        maxTradesPerSession: 4,
        adxMax: 22,
        trailingStop: false,
      }).valid
    ).toBe(true);
  });

  it("caps totalRiskPercent at 5 (tighter than Z: a night scalper fires repeatedly)", () => {
    expect(validatePayloadForType(T, { ...base, totalRiskPercent: 5 }).valid).toBe(true);
    expect(validatePayloadForType(T, { ...base, totalRiskPercent: 5.01 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, totalRiskPercent: 0 }).valid).toBe(false);
  });

  it("rejects non-scalping timeframes", () => {
    expect(validatePayloadForType(T, { ...base, timeframe: "H1" }).valid).toBe(false);
  });

  it("rejects out-of-range or fractional session hours", () => {
    expect(validatePayloadForType(T, { ...base, sessionStartHourGmt: 24 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, sessionEndHourGmt: -1 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, sessionStartHourGmt: 21.5 }).valid).toBe(false);
  });

  it("rejects zero spread/TP/SL multipliers and out-of-range trade counts", () => {
    expect(validatePayloadForType(T, { ...base, maxSpreadPips: 0 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, takeProfitPips: 0 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, stopLossAtrMult: 0 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, maxTradesPerSession: 0 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, maxTradesPerSession: 21 }).valid).toBe(false);
  });

  it("rejects unknown fields and missing required ones", () => {
    expect(validatePayloadForType(T, { ...base, extra: 1 }).valid).toBe(false);
    const { symbol: _s, ...noSymbol } = base;
    expect(validatePayloadForType(T, noSymbol).valid).toBe(false);
  });
});

describe("DEPLOY_STRATEGY_S_SWING schema", () => {
  const T = "DEPLOY_STRATEGY_S_SWING";
  const base = { deployId: "s1", symbol: "GBPUSD", totalRiskPercent: 1 };

  it("is forwarded to the EA", () => {
    expect(forwardedToEa).toContain("DEPLOY_STRATEGY_S_SWING");
  });

  it("accepts the minimal payload and a fully specified one", () => {
    expect(validatePayloadForType(T, base).valid).toBe(true);
    expect(
      validatePayloadForType(T, {
        ...base,
        rewardRiskRatio: 2,
        atrSlMultiplier: 1.5,
        adxMin: 20,
        maxHoldDays: 10,
        trailingStop: true,
      }).valid
    ).toBe(true);
  });

  it("caps totalRiskPercent at 5", () => {
    expect(validatePayloadForType(T, { ...base, totalRiskPercent: 5.01 }).valid).toBe(false);
  });

  it("rejects zero ratios and out-of-range hold days", () => {
    expect(validatePayloadForType(T, { ...base, rewardRiskRatio: 0 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, atrSlMultiplier: 0 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, maxHoldDays: 0 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, maxHoldDays: 61 }).valid).toBe(false);
    expect(validatePayloadForType(T, { ...base, maxHoldDays: 2.5 }).valid).toBe(false);
  });

  it("rejects unknown fields", () => {
    expect(validatePayloadForType(T, { ...base, timeframe: "H4" }).valid).toBe(false);
  });
});

describe("STOP_STRATEGY_DEPLOY schema", () => {
  const T = "STOP_STRATEGY_DEPLOY";

  it("is forwarded to the EA", () => {
    expect(forwardedToEa).toContain("STOP_STRATEGY_DEPLOY");
  });

  it("accepts deployId with and without closePositions", () => {
    expect(validatePayloadForType(T, { deployId: "n1" }).valid).toBe(true);
    expect(validatePayloadForType(T, { deployId: "n1", closePositions: true }).valid).toBe(true);
  });

  it("rejects a missing/empty deployId, non-boolean closePositions and extra fields", () => {
    expect(validatePayloadForType(T, {}).valid).toBe(false);
    expect(validatePayloadForType(T, { deployId: "" }).valid).toBe(false);
    expect(validatePayloadForType(T, { deployId: "n1", closePositions: "yes" }).valid).toBe(false);
    expect(validatePayloadForType(T, { deployId: "n1", symbol: "EURUSD" }).valid).toBe(false);
  });
});
