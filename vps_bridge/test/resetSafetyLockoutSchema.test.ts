import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

/**
 * Wire-level boundary checks for RESET_SAFETY_LOCKOUT -- the in-app
 * unlatch for the EA's equity kill-switch. A no-field command, same shape
 * as CANCEL_PENDINGS/ENABLE_AUTO_STRATEGY: the envelope's accountId picks
 * the terminal, and the EA re-seeds its high-water mark from that
 * terminal's own live equity rather than trusting a number off the wire.
 */
describe("RESET_SAFETY_LOCKOUT envelope acceptance", () => {
  const baseEnvelope = {
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: {},
  };

  it("accepts RESET_SAFETY_LOCKOUT on the signed envelope", () => {
    expect(validateEnvelopeShape({ ...baseEnvelope, type: "RESET_SAFETY_LOCKOUT" }).valid).toBe(true);
  });
});

describe("RESET_SAFETY_LOCKOUT schema boundaries", () => {
  it("accepts an empty payload", () => {
    expect(validatePayloadForType("RESET_SAFETY_LOCKOUT", {}).valid).toBe(true);
  });

  it("rejects unexpected fields", () => {
    // Notably a caller-supplied equity/peak: letting the app dictate the
    // re-armed high-water mark would let it hand itself an arbitrarily
    // large drawdown allowance. The EA reads live equity instead.
    expect(validatePayloadForType("RESET_SAFETY_LOCKOUT", { peakEquity: 999_999 }).valid).toBe(false);
    expect(validatePayloadForType("RESET_SAFETY_LOCKOUT", { confirm: true }).valid).toBe(false);
  });
});
