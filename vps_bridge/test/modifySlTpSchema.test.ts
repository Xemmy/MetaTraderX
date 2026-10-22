import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const ok = (payload: Record<string, unknown>) => validatePayloadForType("MODIFY_SL_TP", payload).valid;

describe("MODIFY_SL_TP", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "MODIFY_SL_TP",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { ticket: 7001, sl: 1900 },
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    // A MessageType can be added, validated, and still silently dropped if
    // it never reaches forwardedToEa -- tsc cannot catch that.
    expect(forwardedToEa).toContain("MODIFY_SL_TP");
  });

  it("requires at least one of sl/tp/slPips/tpPips", () => {
    // A payload naming a scope but no change is a mistake, not a no-op --
    // it would cost the EA a full position sweep for nothing.
    expect(ok({ ticket: 1 })).toBe(false);
    expect(ok({ ticket: 1, sl: 1900 })).toBe(true);
    expect(ok({ ticket: 1, tp: 2100 })).toBe(true);
    expect(ok({ ticket: 1, slPips: 50 })).toBe(true);
    expect(ok({ ticket: 1, tpPips: 80 })).toBe(true);
  });

  it("accepts money mode with positive slMoney/tpMoney only", () => {
    expect(ok({ ticket: 1, mode: "money", slMoney: 50 })).toBe(true);
    expect(ok({ ticket: 1, mode: "money", tpMoney: 100.5 })).toBe(true);
    expect(ok({ applyToAll: true, ticket: 1, mode: "money", slMoney: 20, tpMoney: 40 })).toBe(true);
    expect(ok({ ticket: 1, mode: "money", slMoney: 0 })).toBe(false);
    expect(ok({ ticket: 1, mode: "money", tpMoney: -5 })).toBe(false);
  });

  it("keeps ticket and orderId mutually exclusive", () => {
    expect(ok({ ticket: 1, orderId: "grid-1", sl: 1900 })).toBe(false);
  });

  it("refuses to clear a stop loss, but allows clearing a take profit", () => {
    // The EA never leaves a position unprotected, so 0 is not a way to remove
    // a stop -- while 0 IS the documented "no fixed TP" value.
    expect(ok({ ticket: 1, sl: 0 })).toBe(false);
    expect(ok({ ticket: 1, sl: -1 })).toBe(false);
    expect(ok({ ticket: 1, tp: 0 })).toBe(true);
    expect(ok({ ticket: 1, tp: -1 })).toBe(false);
  });

  describe("direction (per-side batching)", () => {
    it("accepts BUY and SELL alongside applyToAll", () => {
      expect(ok({ ticket: 1, applyToAll: true, direction: "BUY", sl: 1900 })).toBe(true);
      expect(ok({ ticket: 1, applyToAll: true, direction: "SELL", sl: 1900 })).toBe(true);
    });

    it("rejects anything that is not a side", () => {
      expect(ok({ ticket: 1, applyToAll: true, direction: "LONG", sl: 1900 })).toBe(false);
      expect(ok({ ticket: 1, applyToAll: true, direction: "buy", sl: 1900 })).toBe(false);
      expect(ok({ ticket: 1, applyToAll: true, direction: true, sl: 1900 })).toBe(false);
      expect(ok({ ticket: 1, applyToAll: true, direction: 0, sl: 1900 })).toBe(false);
    });

    it("is optional -- omitting it means both sides, exactly as before it existed", () => {
      // The field narrows rather than being required, which is what keeps an
      // EA build that ignores it behaving identically.
      expect(ok({ ticket: 1, applyToAll: true, sl: 1900 })).toBe(true);
      expect(ok({ sl: 1900 })).toBe(true);
    });

    it("is structurally allowed without applyToAll -- the EA refuses that pairing", () => {
      // Deliberately not a schema rule: this schema only enforces envelope
      // shape and ticket/orderId exclusivity, leaving cross-field meaning to
      // the EA (same split as mode/applyToAll, per the schema's own header).
      // BasketManager.mqh rejects direction-without-applyToAll with a logged
      // reason rather than silently matching nothing.
      expect(ok({ ticket: 1, direction: "BUY", sl: 1900 })).toBe(true);
    });
  });

  describe("slMoneySide (loss vs profit-locking money stop)", () => {
    const base = { ticket: 1, applyToAll: true, direction: "SELL", mode: "money", slMoney: 100 };

    it("accepts loss and profit with a positive slMoney", () => {
      expect(ok({ ...base, slMoneySide: "loss" })).toBe(true);
      expect(ok({ ...base, slMoneySide: "profit" })).toBe(true);
    });

    it("rejects anything else, and still rejects a non-positive slMoney", () => {
      expect(ok({ ...base, slMoneySide: "gain" })).toBe(false);
      expect(ok({ ...base, slMoneySide: true })).toBe(false);
      expect(ok({ ...base, slMoney: -100, slMoneySide: "profit" })).toBe(false);
    });

    it("is optional -- omitting it keeps the loss meaning", () => {
      expect(ok(base)).toBe(true);
    });
  });

  describe("moneyBasis (per-position vs combined money amounts)", () => {
    it("accepts perPosition and combined", () => {
      const base = { ticket: 1, applyToAll: true, direction: "BUY", mode: "money", slMoney: 500 };
      expect(ok({ ...base, moneyBasis: "perPosition" })).toBe(true);
      expect(ok({ ...base, moneyBasis: "combined" })).toBe(true);
    });

    it("rejects anything else", () => {
      const base = { ticket: 1, applyToAll: true, direction: "BUY", mode: "money", slMoney: 500 };
      expect(ok({ ...base, moneyBasis: "total" })).toBe(false);
      expect(ok({ ...base, moneyBasis: true })).toBe(false);
    });

    it("is optional -- omitting it keeps the per-position meaning", () => {
      expect(ok({ ticket: 1, mode: "money", slMoney: 500 })).toBe(true);
    });
  });

  it("rejects unknown properties", () => {
    expect(ok({ ticket: 1, sl: 1900, volume: 0.5 })).toBe(false);
  });
});
