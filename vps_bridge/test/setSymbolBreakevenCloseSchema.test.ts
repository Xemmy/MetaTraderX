import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const ok = (payload: Record<string, unknown>) => validatePayloadForType("SET_SYMBOL_BREAKEVEN_CLOSE", payload).valid;

describe("SET_SYMBOL_BREAKEVEN_CLOSE", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "SET_SYMBOL_BREAKEVEN_CLOSE",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { symbol: "XAUUSD", enabled: true },
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    // A MessageType can be added, validated, and still silently dropped if
    // it never reaches forwardedToEa -- tsc cannot catch that.
    expect(forwardedToEa).toContain("SET_SYMBOL_BREAKEVEN_CLOSE");
  });

  it("requires symbol and enabled", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true })).toBe(true);
    expect(ok({ enabled: true })).toBe(false);
    expect(ok({ symbol: "XAUUSD" })).toBe(false);
    expect(ok({})).toBe(false);
  });

  it("rejects an empty symbol", () => {
    expect(ok({ symbol: "", enabled: true })).toBe(false);
  });

  it("disarming needs no buffer fields", () => {
    expect(ok({ symbol: "XAUUSD", enabled: false })).toBe(true);
  });

  it("accepts the three optional buffer overrides together", () => {
    expect(
      ok({ symbol: "XAUUSD", enabled: true, flatFloor: 2.0, spreadMult: 3.0, pctOfPrice: 0.001 }),
    ).toBe(true);
  });

  it("requires flatFloor to be strictly positive when given", () => {
    // The floor is what keeps the buffer from collapsing toward 0 -- 0 or a
    // negative floor would defeat the entire reason it exists.
    expect(ok({ symbol: "XAUUSD", enabled: true, flatFloor: 0 })).toBe(false);
    expect(ok({ symbol: "XAUUSD", enabled: true, flatFloor: -1 })).toBe(false);
    expect(ok({ symbol: "XAUUSD", enabled: true, flatFloor: 0.01 })).toBe(true);
  });

  it("allows spreadMult and pctOfPrice to be 0, each disabling that term", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, spreadMult: 0 })).toBe(true);
    expect(ok({ symbol: "XAUUSD", enabled: true, pctOfPrice: 0 })).toBe(true);
  });

  it("bounds spreadMult to [0, 20] -- a usability ceiling, not a safety one", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, spreadMult: 20 })).toBe(true);
    expect(ok({ symbol: "XAUUSD", enabled: true, spreadMult: 20.01 })).toBe(false);
    expect(ok({ symbol: "XAUUSD", enabled: true, spreadMult: -1 })).toBe(false);
  });

  it("bounds pctOfPrice to [0, 0.05] (5%)", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, pctOfPrice: 0.05 })).toBe(true);
    expect(ok({ symbol: "XAUUSD", enabled: true, pctOfPrice: 0.0501 })).toBe(false);
    expect(ok({ symbol: "XAUUSD", enabled: true, pctOfPrice: -0.001 })).toBe(false);
  });

  it("rejects unknown properties", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, targetMoney: 100 })).toBe(false);
  });

  it("accepts targetProfitMoney, including 0 as an explicit buffer-only sentinel", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, targetProfitMoney: 100 })).toBe(true);
    expect(ok({ symbol: "XAUUSD", enabled: true, targetProfitMoney: 0 })).toBe(true);
  });

  it("rejects a negative targetProfitMoney", () => {
    expect(ok({ symbol: "XAUUSD", enabled: true, targetProfitMoney: -1 })).toBe(false);
  });
});
