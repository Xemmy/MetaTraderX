import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const ok = (payload: Record<string, unknown>) => validatePayloadForType("SET_GLOBAL_BREAKEVEN_TRAIL", payload).valid;

describe("SET_GLOBAL_BREAKEVEN_TRAIL", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "SET_GLOBAL_BREAKEVEN_TRAIL",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { enabled: true, stepPips: 5 },
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    // A MessageType can be added, validated, and still silently dropped if
    // it never reaches forwardedToEa -- tsc cannot catch that.
    expect(forwardedToEa).toContain("SET_GLOBAL_BREAKEVEN_TRAIL");
  });

  it("requires enabled", () => {
    expect(ok({ enabled: true, stepPips: 5 })).toBe(true);
    expect(ok({ stepPips: 5 })).toBe(false);
    expect(ok({})).toBe(false);
  });

  it("disarming needs no stepPips", () => {
    expect(ok({ enabled: false })).toBe(true);
  });

  it("stepPips is optional but must be above 0 when present", () => {
    expect(ok({ enabled: true })).toBe(true);
    expect(ok({ enabled: true, stepPips: 0 })).toBe(false);
    expect(ok({ enabled: true, stepPips: -1 })).toBe(false);
    expect(ok({ enabled: true, stepPips: 1000 })).toBe(true);
    expect(ok({ enabled: true, stepPips: 5000 })).toBe(true); // no upper limit
  });

  it("coverage is optional and limited to ALL/HALF", () => {
    expect(ok({ enabled: true, coverage: "ALL" })).toBe(true);
    expect(ok({ enabled: true, coverage: "HALF" })).toBe(true);
    expect(ok({ enabled: false, stepPips: 5, coverage: "HALF" })).toBe(true);
    expect(ok({ enabled: true, coverage: "half" })).toBe(false);
    expect(ok({ enabled: true, coverage: "QUARTER" })).toBe(false);
    expect(ok({ enabled: true, coverage: 50 })).toBe(false);
  });

  it("rejects unknown properties", () => {
    expect(ok({ enabled: true, stepPips: 5, thresholdMoney: 20 })).toBe(false);
  });
});
