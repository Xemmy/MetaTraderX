import { describe, expect, it } from "vitest";
import { computeSignature, describeVerifyFailure, verifySignedEnvelope, type SignedEnvelope } from "../src/security/hmac";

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

  it("rejects a signature with a trailing odd nibble or non-hex tail", () => {
    const good = envelope().signature;
    for (const bad of [good.slice(0, -1), good + "zz", good.slice(0, 62) + "zz", ""]) {
      const result = verifySignedEnvelope(SECRET, envelope({ signature: bad }), 3000, 1_732_000_000_000);
      expect(result).toEqual({ valid: false, reason: "signature_mismatch" });
    }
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

/**
 * Phase 5 (plain language): the wire keeps the machine-stable
 * "invalid_timestamp"/"timestamp_expired"/"signature_mismatch" tokens for
 * logging, but the trader-facing SIGNATURE_INVALID detail sent over the
 * wire must be a plain sentence, not the token itself.
 */
describe("describeVerifyFailure", () => {
  it("describes an invalid timestamp in plain language", () => {
    expect(describeVerifyFailure("invalid_timestamp")).not.toMatch(/^invalid_timestamp$/);
    expect(describeVerifyFailure("invalid_timestamp")).toMatch(/timestamp/i);
  });

  it("describes an expired timestamp in plain language", () => {
    expect(describeVerifyFailure("timestamp_expired")).not.toMatch(/^timestamp_expired$/);
    expect(describeVerifyFailure("timestamp_expired")).toMatch(/clock|date and time/i);
  });

  it("describes a signature mismatch in plain language", () => {
    expect(describeVerifyFailure("signature_mismatch")).not.toMatch(/^signature_mismatch$/);
    expect(describeVerifyFailure("signature_mismatch")).toMatch(/signature/i);
  });

  it("never returns a raw snake_case token for any reason, including undefined", () => {
    for (const reason of ["invalid_timestamp", "timestamp_expired", "signature_mismatch", undefined] as const) {
      expect(describeVerifyFailure(reason)).not.toMatch(/_/);
    }
  });
});

/**
 * Routing fields inside the signature.
 *
 * `accountId` decides which real-money account an order lands on, and
 * `broadcast` turns one order into an order on every connected terminal.
 * Both used to sit outside the signed message as "routing metadata", which
 * meant anyone able to alter a frame in flight could retarget or fan out a
 * signed order without invalidating it.
 *
 * The reference hexes below are shared with
 * android_app/test/hmac_signer_test.dart. If either side's rendering of the
 * routing segment drifts, these two suites disagree and every message signed
 * by the app is rejected by the bridge -- so they are pinned in both places
 * deliberately, not duplicated by accident.
 */
describe("computeSignature routing coverage", () => {
  const REFERENCE_SECRET = "test-secret";
  const REFERENCE_TS = 1700000000000;
  const REFERENCE_NONCE = "abc123";
  const REFERENCE_PAYLOAD = { orderId: "ord-1", symbol: "EURUSD", side: "BUY", volume: 0.1, stopLoss: 1.05 };

  const sign = (accountId?: string, broadcast?: boolean) =>
    computeSignature(REFERENCE_SECRET, "EXECUTE_ORDER", REFERENCE_TS, REFERENCE_NONCE, REFERENCE_PAYLOAD, accountId, broadcast);

  it("matches the cross-language reference with no routing fields", () => {
    expect(sign()).toBe("d6bc30538e3e91d8e611ed5dd68fcda21ce8ae622e01a1d59dee91f67090ea39");
  });

  it("matches the cross-language reference with an accountId", () => {
    expect(sign("acct-7")).toBe("a0a108281b0f95e9571d1c3f851242d4b82f803074bb5f9fd21cd23aceb15a28");
  });

  it("matches the cross-language reference with broadcast set", () => {
    expect(sign(undefined, true)).toBe("59d96f018e5c443fa8c3a7a2e062077ca106cddee1c4a11be4979cba0ed02683");
  });

  it("treats an omitted broadcast and an explicit false as the same message", () => {
    expect(sign(undefined, false)).toBe(sign());
  });

  // Offline command queue idempotency key: spliced in before the payload only
  // when present. Shared with android_app/test/hmac_signer_test.dart.
  it("matches the cross-language reference with a msgId", () => {
    const signed = computeSignature(
      REFERENCE_SECRET, "EXECUTE_ORDER", REFERENCE_TS, REFERENCE_NONCE, REFERENCE_PAYLOAD, "acct-7", undefined, "queue-msg-0001"
    );
    expect(signed).toBe("dee9011c3eaf4dbdc284cd9b7a7c92e0c71dc98601c65b20d419d3175e1ec9b4");
  });

  it("signs an absent msgId exactly as the pre-msgId format (older clients keep verifying)", () => {
    expect(
      computeSignature(REFERENCE_SECRET, "EXECUTE_ORDER", REFERENCE_TS, REFERENCE_NONCE, REFERENCE_PAYLOAD, "acct-7", undefined, undefined)
    ).toBe(sign("acct-7"));
  });

  it("rejects an envelope whose msgId was swapped after signing", () => {
    const now = 1_732_000_000_000;
    const signature = computeSignature(SECRET, "CLOSE_ALL", now, "n-msg", {}, undefined, undefined, "queue-msg-0001");
    const env: SignedEnvelope = { type: "CLOSE_ALL", timestamp: now, nonce: "n-msg", signature, payload: {}, msgId: "queue-msg-0002" };
    expect(verifySignedEnvelope(SECRET, env, 3000, now)).toEqual({ valid: false, reason: "signature_mismatch" });
    env.msgId = undefined;
    expect(verifySignedEnvelope(SECRET, env, 3000, now)).toEqual({ valid: false, reason: "signature_mismatch" });
  });

  it("rejects an envelope whose accountId was retargeted after signing", () => {
    const now = 1_732_000_000_000;
    const signature = computeSignature(SECRET, "EXECUTE_ORDER", now, "n-route", { ticket: 1 }, "acct-a");
    const retargeted = {
      type: "EXECUTE_ORDER",
      timestamp: now,
      nonce: "n-route",
      signature,
      payload: { ticket: 1 },
      accountId: "acct-b",
    };
    expect(verifySignedEnvelope(SECRET, retargeted, 3000, now)).toEqual({
      valid: false,
      reason: "signature_mismatch",
    });
  });

  it("rejects an envelope upgraded to a Trade Copier broadcast after signing", () => {
    const now = 1_732_000_000_000;
    const signature = computeSignature(SECRET, "EXECUTE_ORDER", now, "n-fan", { ticket: 1 }, "acct-a");
    const fannedOut = {
      type: "EXECUTE_ORDER",
      timestamp: now,
      nonce: "n-fan",
      signature,
      payload: { ticket: 1 },
      accountId: "acct-a",
      broadcast: true,
    };
    expect(verifySignedEnvelope(SECRET, fannedOut, 3000, now)).toEqual({
      valid: false,
      reason: "signature_mismatch",
    });
  });
});
