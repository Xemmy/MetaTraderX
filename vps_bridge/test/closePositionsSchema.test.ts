import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const ok = (payload: Record<string, unknown>) => validatePayloadForType("CLOSE_POSITIONS", payload).valid;

describe("CLOSE_POSITIONS", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "CLOSE_POSITIONS",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { tickets: [101, 102] },
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    // A MessageType can be added, validated, and still silently dropped if
    // it never reaches forwardedToEa -- tsc cannot catch that.
    expect(forwardedToEa).toContain("CLOSE_POSITIONS");
  });

  it("requires a non-empty tickets array", () => {
    expect(ok({ tickets: [101] })).toBe(true);
    expect(ok({ tickets: [] })).toBe(false);
    expect(ok({})).toBe(false);
  });

  it("rejects non-positive and non-integer tickets", () => {
    expect(ok({ tickets: [0] })).toBe(false);
    expect(ok({ tickets: [-5] })).toBe(false);
    expect(ok({ tickets: [1.5] })).toBe(false);
    expect(ok({ tickets: ["101"] })).toBe(false);
  });

  it("rejects duplicate tickets", () => {
    expect(ok({ tickets: [101, 101] })).toBe(false);
  });

  it("caps the list at 50 tickets -- a usability ceiling, not a safety one", () => {
    const fifty = Array.from({ length: 50 }, (_, i) => i + 1);
    expect(ok({ tickets: fifty })).toBe(true);
    expect(ok({ tickets: [...fifty, 51] })).toBe(false);
  });

  it("accepts an optional reason label of at most 64 chars", () => {
    expect(ok({ tickets: [101], reason: "CLOSE_TOP_2" })).toBe(true);
    expect(ok({ tickets: [101], reason: "x".repeat(65) })).toBe(false);
  });

  it("rejects unknown properties", () => {
    expect(ok({ tickets: [101], symbol: "XAUUSD" })).toBe(false);
  });
});
