import { describe, expect, it, vi } from "vitest";
import { issueAccessToken, verifyAccessToken } from "../src/security/jwt";

const SECRET = "test-jwt-secret";
const ISSUER = "mtx-vps-bridge";
const AUDIENCE = "mtx-android-app";

describe("issueAccessToken / verifyAccessToken", () => {
  it("round-trips a token, exposing the subject as a claim", () => {
    const token = issueAccessToken("device-1", SECRET, ISSUER, AUDIENCE, 30);
    const result = verifyAccessToken(token, SECRET, ISSUER, AUDIENCE);
    expect(result).toEqual({ valid: true, claims: { sub: "device-1" } });
  });

  it("rejects a missing token", () => {
    expect(verifyAccessToken(undefined, SECRET, ISSUER, AUDIENCE)).toEqual({
      valid: false,
      reason: "missing_token",
    });
  });

  it("rejects a token signed with the wrong secret", () => {
    const token = issueAccessToken("device-1", "wrong-secret", ISSUER, AUDIENCE, 30);
    const result = verifyAccessToken(token, SECRET, ISSUER, AUDIENCE);
    expect(result).toEqual({ valid: false, reason: "invalid_signature" });
  });

  it("rejects a token for the wrong issuer", () => {
    const token = issueAccessToken("device-1", SECRET, "someone-else", AUDIENCE, 30);
    const result = verifyAccessToken(token, SECRET, ISSUER, AUDIENCE);
    expect(result).toEqual({ valid: false, reason: "invalid_signature" });
  });

  it("rejects a token for the wrong audience", () => {
    const token = issueAccessToken("device-1", SECRET, ISSUER, "someone-else", 30);
    const result = verifyAccessToken(token, SECRET, ISSUER, AUDIENCE);
    expect(result).toEqual({ valid: false, reason: "invalid_signature" });
  });

  it("rejects an expired token", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2020-01-01T00:00:00Z"));
    const token = issueAccessToken("device-1", SECRET, ISSUER, AUDIENCE, 1);
    vi.setSystemTime(new Date("2020-01-03T00:00:00Z"));
    const result = verifyAccessToken(token, SECRET, ISSUER, AUDIENCE);
    expect(result).toEqual({ valid: false, reason: "expired" });
    vi.useRealTimers();
  });

  it("rejects a malformed token rather than throwing", () => {
    // jsonwebtoken classifies "not even 3 dot-separated segments" as a
    // JsonWebTokenError too (same class as a signature mismatch) --
    // "malformed_token" only covers something jsonwebtoken itself doesn't
    // recognize as its own error type, which in practice never happens.
    const result = verifyAccessToken("not-a-jwt", SECRET, ISSUER, AUDIENCE);
    expect(result.valid).toBe(false);
    expect(result.reason).toBe("invalid_signature");
  });
});
