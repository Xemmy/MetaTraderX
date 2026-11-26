import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";
import { regimeIfForSymbol } from "../src/risk/gridRiskGuard";

const base = { orderId: "d1", ticket: 0, status: "REJECTED", timestamp: 1_700_000_000_000 };

describe("TRADE_UPDATE reason/retcode", () => {
  it("accepts a rejection carrying a reason and retcode", () => {
    expect(validatePayloadForType("TRADE_UPDATE", { ...base, reason: "unknown symbol XAUUSDc", retcode: 10018 }).valid).toBe(true);
  });
  it("still accepts a bare rejection (older EA)", () => {
    expect(validatePayloadForType("TRADE_UPDATE", base).valid).toBe(true);
  });
  it("rejects an over-long reason and unknown fields", () => {
    expect(validatePayloadForType("TRADE_UPDATE", { ...base, reason: "x".repeat(201) }).valid).toBe(false);
    expect(validatePayloadForType("TRADE_UPDATE", { ...base, extra: 1 }).valid).toBe(false);
  });
});

describe("regimeIfForSymbol", () => {
  const regime = { symbol: "EURUSD", regime: "TRENDING" as const };
  it("keeps a reading for the same symbol, case-insensitively", () => {
    expect(regimeIfForSymbol(regime, "eurusd")).toBe(regime);
  });
  it("drops a reading computed for a different symbol", () => {
    expect(regimeIfForSymbol(regime, "XAUUSD")).toBeUndefined();
  });
  it("returns undefined when there is no reading", () => {
    expect(regimeIfForSymbol(undefined, "XAUUSD")).toBeUndefined();
  });
});
