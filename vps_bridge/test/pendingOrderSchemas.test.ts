import { describe, expect, it } from "vitest";
import { forwardedToEa } from "../src/relay";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

/**
 * Per-order pending management: CANCEL_PENDING_ORDER and MODIFY_PENDING_ORDER.
 * Side/distance rules live in the EA (it has the live quote); these pin the
 * wire shape and -- the silent failure modes -- envelope + relay registration.
 */
const baseEnvelope = {
  timestamp: 1_700_000_000_000,
  nonce: "abcdefgh1234",
  signature: "a".repeat(64),
};

describe("pending order commands registration", () => {
  it("CANCEL_PENDING_ORDER is accepted on the envelope and forwarded to the EA", () => {
    expect(validateEnvelopeShape({ ...baseEnvelope, type: "CANCEL_PENDING_ORDER", payload: { ticket: 1 } }).valid).toBe(true);
    expect(forwardedToEa).toContain("CANCEL_PENDING_ORDER");
  });

  it("MODIFY_PENDING_ORDER is accepted on the envelope and forwarded to the EA", () => {
    expect(validateEnvelopeShape({ ...baseEnvelope, type: "MODIFY_PENDING_ORDER", payload: { ticket: 1, sl: 0 } }).valid).toBe(true);
    expect(forwardedToEa).toContain("MODIFY_PENDING_ORDER");
  });
});

describe("CANCEL_PENDING_ORDER schema", () => {
  it("accepts a ticket", () => {
    expect(validatePayloadForType("CANCEL_PENDING_ORDER", { ticket: 2001 }).valid).toBe(true);
  });

  it("rejects a missing, zero or fractional ticket and extra fields", () => {
    expect(validatePayloadForType("CANCEL_PENDING_ORDER", {}).valid).toBe(false);
    expect(validatePayloadForType("CANCEL_PENDING_ORDER", { ticket: 0 }).valid).toBe(false);
    expect(validatePayloadForType("CANCEL_PENDING_ORDER", { ticket: 1.5 }).valid).toBe(false);
    expect(validatePayloadForType("CANCEL_PENDING_ORDER", { ticket: 1, all: true }).valid).toBe(false);
  });
});

describe("MODIFY_PENDING_ORDER schema", () => {
  it("accepts any single field and any combination", () => {
    for (const extra of [{ price: 2380.5 }, { sl: 2370 }, { tp: 2400 }, { expiresInMinutes: 60 }]) {
      expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, ...extra }).valid).toBe(true);
    }
    expect(
      validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, price: 2380.5, sl: 2370, tp: 2400, expiresInMinutes: 0 }).valid,
    ).toBe(true);
  });

  it("accepts 0 for sl/tp (remove) and expiresInMinutes (GTC)", () => {
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, sl: 0, tp: 0 }).valid).toBe(true);
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, expiresInMinutes: 0 }).valid).toBe(true);
  });

  it("rejects a ticket with nothing to change", () => {
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001 }).valid).toBe(false);
  });

  it("rejects non-positive prices, negative stops and unknown fields", () => {
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, price: 0 }).valid).toBe(false);
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, sl: -1 }).valid).toBe(false);
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, expiresInMinutes: -5 }).valid).toBe(false);
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, expiresInMinutes: 525_601 }).valid).toBe(false);
    // An absolute epoch is not accepted: it would be in the wrong timezone.
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, expiry: 1_800_000_000 }).valid).toBe(false);
    // Volume is deliberately absent: MT5 cannot resize a pending order in place.
    expect(validatePayloadForType("MODIFY_PENDING_ORDER", { ticket: 2001, volume: 0.1 }).valid).toBe(false);
  });
});
