import { describe, expect, it } from "vitest";
import { computeSignature, verifySignedEnvelope, type SignedEnvelope } from "../src/security/hmac";

const SECRET = "test-secret";

function envelope(overrides: Partial<SignedEnvelope> = {}, now = 1_732_000_000_000): SignedEnvelope {
  const type = overrides.type ?? "EXECUTE_ORDER";
  const timestamp = overrides.timestamp ?? now;
  const nonce = overrides.nonce ?? "nonce-1";
  const payload = overrides.payload ?? { orderId: "o1" };
  const signature = overrides.signature ?? computeSignature(SECRET, type, timestamp, nonce, payload);
  return { type, timestamp, nonce, signature, payload, ...overrides };
}

describe("verifySignedEnvelope", () => {
  it("accepts a correctly signed, fresh envelope", () => {
    const result = verifySignedEnvelope(SECRET, envelope(), 3000, 1_732_000_000_000);
    expect(result).toEqual({ valid: true });
  });

  it("rejects a tampered payload (signature no longer matches)", () => {
    const env = envelope();
    env.payload = { orderId: "different" };
    const result = verifySignedEnvelope(SECRET, env, 3000, 1_732_000_000_000);
    expect(result).toEqual({ valid: false, reason: "signature_mismatch" });
  });

  it("rejects a tampered type", () => {
    const env = envelope();
    env.type = "CLOSE_ALL";
    const result = verifySignedEnvelope(SECRET, env, 3000, 1_732_000_000_000);
    expect(result.valid).toBe(false);
    expect(result.reason).toBe("signature_mismatch");
  });

  it("rejects the wrong secret", () => {
    const result = verifySignedEnvelope("wrong-secret", envelope(), 3000, 1_732_000_000_000);
    expect(result).toEqual({ valid: false, reason: "signature_mismatch" });
  });

  it("rejects a non-finite timestamp", () => {
    const env = envelope({ timestamp: Number.NaN });
    const result = verifySignedEnvelope(SECRET, env, 3000, 1_732_000_000_000);
    expect(result).toEqual({ valid: false, reason: "invalid_timestamp" });
  });

  it("accepts a timestamp exactly at the skew boundary", () => {
    const now = 1_732_000_000_000;
    const env = envelope({ timestamp: now - 3000 }, now);
    const result = verifySignedEnvelope(SECRET, env, 3000, now);
    expect(result.valid).toBe(true);
  });

  it("rejects a timestamp a hair past the skew boundary (too old)", () => {
    const now = 1_732_000_000_000;
    const env = envelope({ timestamp: now - 3001 }, now);
    const result = verifySignedEnvelope(SECRET, env, 3000, now);
    expect(result).toEqual({ valid: false, reason: "timestamp_expired" });
  });

  it("rejects a future-dated timestamp past the skew boundary", () => {
    const now = 1_732_000_000_000;
    const env = envelope({ timestamp: now + 3001 }, now);
    const result = verifySignedEnvelope(SECRET, env, 3000, now);
    expect(result).toEqual({ valid: false, reason: "timestamp_expired" });
  });

  it("rejects a missing/empty signature rather than throwing", () => {
    const env = envelope({ signature: "" });
    const result = verifySignedEnvelope(SECRET, env, 3000, 1_732_000_000_000);
    expect(result).toEqual({ valid: false, reason: "signature_mismatch" });
  });

  it("sorts object keys recursively before signing, independent of insertion order", () => {
    const a = computeSignature(SECRET, "EXECUTE_ORDER", 1000, "n1", { b: 1, a: 2 });
    const b = computeSignature(SECRET, "EXECUTE_ORDER", 1000, "n1", { a: 2, b: 1 });
    expect(a).toBe(b);
  });
});
