import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";
import { SYMBOL_BEARING_TYPES } from "../src/utils/symbolMapper";

const ok = (payload: Record<string, unknown>) => validatePayloadForType("SET_SYMBOL_BREAKEVEN_LOCK", payload).valid;

describe("SET_SYMBOL_BREAKEVEN_LOCK", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "SET_SYMBOL_BREAKEVEN_LOCK",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { symbol: "XAUUSD", enabled: true, thresholdMoney: 20 },
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    // A MessageType can be added, validated, and still silently dropped if
    // it never reaches forwardedToEa -- tsc cannot catch that.
    expect(forwardedToEa).toContain("SET_SYMBOL_BREAKEVEN_LOCK");
  });

  it("is registered as symbol-bearing so a suffixed-symbol broker still matches", () => {
    // The same silent-killer class validator.ts's typesWithTopLevelSymbol
    // doc comment warns about: forwarded + has a top-level `symbol` but
    // missing from SYMBOL_BEARING_TYPES means it ACKs green and matches
    // nothing on a broker that suffixes symbols (e.g. "XAUUSD.m").
    expect(SYMBOL_BEARING_TYPES.has("SET_SYMBOL_BREAKEVEN_LOCK")).toBe(true);
  });

  it("requires symbol and enabled", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, thresholdMoney: 20 })).toBe(true);
    expect(ok({ enabled: true, thresholdMoney: 20 })).toBe(false);
    expect(ok({ symbol: "XAUUSD" })).toBe(false);
    expect(ok({})).toBe(false);
  });

  it("rejects an empty symbol", () => {
    expect(ok({ symbol: "", enabled: true, thresholdMoney: 20 })).toBe(false);
  });

  it("disarming needs no threshold", () => {
    expect(ok({ symbol: "XAUUSD", enabled: false })).toBe(true);
  });

  it("accepts thresholdMoney of 0 and rejects a negative one", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, thresholdMoney: 0 })).toBe(true);
    expect(ok({ symbol: "XAUUSD", enabled: true, thresholdMoney: -1 })).toBe(false);
  });

  it("rejects unknown properties", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, thresholdMoney: 20, flatFloor: 2 })).toBe(false);
  });
});
