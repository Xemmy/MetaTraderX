import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

/**
 * Wire-level boundary checks for the Dashboard Auto-Strategy toggle
 * (ENABLE_AUTO_STRATEGY / DISABLE_AUTO_STRATEGY) -- both are no-field
 * commands, same shape as CANCEL_PENDINGS/CLOSE_ALL/NUKE_ALL.
 */
describe("ENABLE_AUTO_STRATEGY / DISABLE_AUTO_STRATEGY envelope acceptance", () => {
  const baseEnvelope = {
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: {},
  };

  it("accepts ENABLE_AUTO_STRATEGY on the signed envelope", () => {
    expect(validateEnvelopeShape({ ...baseEnvelope, type: "ENABLE_AUTO_STRATEGY" }).valid).toBe(true);
  });

  it("accepts DISABLE_AUTO_STRATEGY on the signed envelope", () => {
    expect(validateEnvelopeShape({ ...baseEnvelope, type: "DISABLE_AUTO_STRATEGY" }).valid).toBe(true);
  });
});

describe("ENABLE_AUTO_STRATEGY / DISABLE_AUTO_STRATEGY schema boundaries", () => {
  it("accepts an empty payload for ENABLE_AUTO_STRATEGY", () => {
    expect(validatePayloadForType("ENABLE_AUTO_STRATEGY", {}).valid).toBe(true);
  });

  it("accepts an empty payload for DISABLE_AUTO_STRATEGY", () => {
    expect(validatePayloadForType("DISABLE_AUTO_STRATEGY", {}).valid).toBe(true);
  });

  it("rejects unexpected fields on ENABLE_AUTO_STRATEGY", () => {
    expect(validatePayloadForType("ENABLE_AUTO_STRATEGY", { enabled: true }).valid).toBe(false);
  });

  it("rejects unexpected fields on DISABLE_AUTO_STRATEGY", () => {
    expect(validatePayloadForType("DISABLE_AUTO_STRATEGY", { reason: "manual" }).valid).toBe(false);
  });
});
