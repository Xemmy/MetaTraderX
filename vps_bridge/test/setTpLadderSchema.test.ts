import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";
import { SYMBOL_BEARING_TYPES } from "../src/utils/symbolMapper";

const ok = (payload: Record<string, unknown>) => validatePayloadForType("SET_TP_LADDER", payload).valid;

const level = (over: Record<string, unknown> = {}) => ({ price: 21.0, percent: 50, ...over });

describe("SET_TP_LADDER", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "SET_TP_LADDER",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { ticket: 7001, direction: "BUY", levels: [level()] },
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    // A MessageType can be added, validated, and still silently dropped if
    // it never reaches forwardedToEa -- tsc cannot catch that.
    expect(forwardedToEa).toContain("SET_TP_LADDER");
  });

  it("has no top-level symbol field, so it correctly stays out of SYMBOL_BEARING_TYPES", () => {
    // ticket identifies the symbol (same convention MODIFY_SL_TP's
    // applyToAll+direction scope uses) -- there is nothing here for
    // withResolvedSymbol to resolve.
    expect(SYMBOL_BEARING_TYPES.has("SET_TP_LADDER")).toBe(false);
  });

  it("requires ticket, direction and levels", () => {
    expect(ok({ direction: "BUY", levels: [] })).toBe(false);
    expect(ok({ ticket: 1, levels: [] })).toBe(false);
    expect(ok({ ticket: 1, direction: "BUY" })).toBe(false);
    expect(ok({ ticket: 1, direction: "BUY", levels: [] })).toBe(true);
  });

  it("rejects a non-positive ticket", () => {
    expect(ok({ ticket: 0, direction: "BUY", levels: [] })).toBe(false);
    expect(ok({ ticket: -1, direction: "BUY", levels: [] })).toBe(false);
  });

  it("rejects anything that is not a side", () => {
    expect(ok({ ticket: 1, direction: "LONG", levels: [] })).toBe(false);
    expect(ok({ ticket: 1, direction: "buy", levels: [] })).toBe(false);
  });

  it("accepts an empty levels array -- clears any armed ladder for this scope", () => {
    expect(ok({ ticket: 1, direction: "SELL", levels: [] })).toBe(true);
  });

  it("caps levels at 3, mirroring TP1/TP2/TP3 elsewhere in this protocol", () => {
    expect(ok({ ticket: 1, direction: "BUY", levels: [level(), level(), level()] })).toBe(true);
    expect(ok({ ticket: 1, direction: "BUY", levels: [level(), level(), level(), level()] })).toBe(false);
  });

  it("accepts mode: pips or price", () => {
    expect(ok({ ticket: 1, direction: "BUY", mode: "price", levels: [level()] })).toBe(true);
    expect(ok({ ticket: 1, direction: "BUY", mode: "pips", levels: [{ pips: 50, percent: 50 }] })).toBe(true);
    expect(ok({ ticket: 1, direction: "BUY", mode: "percent", levels: [level()] })).toBe(false);
  });

  describe("each level", () => {
    it("requires percent", () => {
      expect(ok({ ticket: 1, direction: "BUY", levels: [{ price: 21.0 }] })).toBe(false);
    });

    it("requires at least one of price/pips", () => {
      expect(ok({ ticket: 1, direction: "BUY", levels: [{ percent: 50 }] })).toBe(false);
      expect(ok({ ticket: 1, direction: "BUY", levels: [{ price: 21.0, percent: 50 }] })).toBe(true);
      expect(ok({ ticket: 1, direction: "BUY", levels: [{ pips: 50, percent: 50 }] })).toBe(true);
    });

    it("rejects a non-positive price or pips", () => {
      expect(ok({ ticket: 1, direction: "BUY", levels: [level({ price: 0 })] })).toBe(false);
      expect(ok({ ticket: 1, direction: "BUY", levels: [level({ price: -1 })] })).toBe(false);
      expect(ok({ ticket: 1, direction: "BUY", levels: [{ pips: 0, percent: 50 }] })).toBe(false);
    });

    it("bounds percent to (0, 100] -- 0% is a no-op, >100% is meaningless", () => {
      expect(ok({ ticket: 1, direction: "BUY", levels: [level({ percent: 0 })] })).toBe(false);
      expect(ok({ ticket: 1, direction: "BUY", levels: [level({ percent: -1 })] })).toBe(false);
      expect(ok({ ticket: 1, direction: "BUY", levels: [level({ percent: 100 })] })).toBe(true);
      expect(ok({ ticket: 1, direction: "BUY", levels: [level({ percent: 101 })] })).toBe(false);
    });

    it("rejects unknown properties on a level", () => {
      expect(ok({ ticket: 1, direction: "BUY", levels: [level({ trigger: "close" })] })).toBe(false);
    });
  });

  it("rejects unknown top-level properties", () => {
    expect(ok({ ticket: 1, direction: "BUY", levels: [], applyToAll: true })).toBe(false);
    expect(ok({ ticket: 1, direction: "BUY", levels: [], orderId: "grid-1" })).toBe(false);
  });
});
