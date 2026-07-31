import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

/**
 * GET_REGIME_SNAPSHOT is the first app-originated message the bridge
 * answers itself instead of relaying, so the two halves of its wiring are
 * worth pinning: the envelope's `type` enum has to accept it (or the
 * request is rejected before the handler is ever reached), and its payload
 * schema has to stay a bare read request -- no order fields smuggled in
 * alongside the symbol.
 */
describe("GET_REGIME_SNAPSHOT envelope acceptance", () => {
  const envelope = {
    type: "GET_REGIME_SNAPSHOT",
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: { symbol: "EURUSD" },
  };

  it("accepts the type on the signed envelope", () => {
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  it("accepts it with an explicit accountId (multi-terminal routing)", () => {
    expect(validateEnvelopeShape({ ...envelope, accountId: "12345678" }).valid).toBe(true);
  });
});

describe("GET_REGIME_SNAPSHOT payload schema", () => {
  it("accepts a bare symbol request", () => {
    expect(validatePayloadForType("GET_REGIME_SNAPSHOT", { symbol: "EURUSD" }).valid).toBe(true);
  });

  it("accepts a broker-suffixed symbol without normalizing its case", () => {
    expect(validatePayloadForType("GET_REGIME_SNAPSHOT", { symbol: "XAUUSDm" }).valid).toBe(true);
  });

  it("rejects a missing symbol", () => {
    const result = validatePayloadForType("GET_REGIME_SNAPSHOT", {});
    expect(result.valid).toBe(false);
  });

  it("rejects an empty symbol", () => {
    expect(validatePayloadForType("GET_REGIME_SNAPSHOT", { symbol: "" }).valid).toBe(false);
  });

  it("rejects an oversized symbol", () => {
    expect(validatePayloadForType("GET_REGIME_SNAPSHOT", { symbol: "X".repeat(17) }).valid).toBe(false);
  });

  it("rejects anything beyond the symbol -- this request must never carry order fields", () => {
    const result = validatePayloadForType("GET_REGIME_SNAPSHOT", { symbol: "EURUSD", volume: 1.0 });
    expect(result.valid).toBe(false);
  });
});
