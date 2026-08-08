import { describe, expect, it, vi } from "vitest";
import jwt from "jsonwebtoken";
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

/**
 * Per-device account scoping (AccessTokenClaims.accounts).
 *
 * Broadcasts carry an accountId for the client to filter on, so without a
 * server-side scope every paired device sees every account's balance,
 * positions and P&L. The claim is optional: absent means unrestricted, which
 * is the single-trader default and what every previously minted token is.
 */
describe("account scoping claim", () => {
  it("mints an unrestricted token when no accounts are given", () => {
    const token = issueAccessToken("device-1", SECRET, ISSUER, AUDIENCE, 30);
    const result = verifyAccessToken(token, SECRET, ISSUER, AUDIENCE);
    expect(result.valid).toBe(true);
    // Undefined, not an empty list -- an empty scope would mean "may see
    // nothing", which is a different and much stricter thing.
    expect(result.claims?.accounts).toBeUndefined();
  });

  it("round-trips an account scope", () => {
    const token = issueAccessToken("device-1", SECRET, ISSUER, AUDIENCE, 30, ["acct-a", "acct-b"]);
    const result = verifyAccessToken(token, SECRET, ISSUER, AUDIENCE);
    expect(result.valid).toBe(true);
    expect(result.claims?.accounts).toEqual(["acct-a", "acct-b"]);
  });

  it("treats an empty account list as unrestricted rather than minting an unusable token", () => {
    // issue-token.ts refuses this at the CLI; if it reaches here it must
    // behave like the omitted case, not like "scoped to nothing".
    const token = issueAccessToken("device-1", SECRET, ISSUER, AUDIENCE, 30, []);
    const result = verifyAccessToken(token, SECRET, ISSUER, AUDIENCE);
    expect(result.valid).toBe(true);
    expect(result.claims?.accounts).toBeUndefined();
  });

  it("rejects a token whose accounts claim is present but malformed", () => {
    // Falling back to "unrestricted" here would turn a scoping mistake into
    // full access to every account -- the opposite of the intent.
    const token = jwt.sign({ accounts: "acct-a" }, SECRET, {
      subject: "device-1",
      issuer: ISSUER,
      audience: AUDIENCE,
      algorithm: "HS256",
      expiresIn: "30d",
    });
    expect(verifyAccessToken(token, SECRET, ISSUER, AUDIENCE)).toEqual({
      valid: false,
      reason: "invalid_claims",
    });
  });

  it("rejects a token whose accounts claim contains a non-string entry", () => {
    const token = jwt.sign({ accounts: ["acct-a", 42] }, SECRET, {
      subject: "device-1",
      issuer: ISSUER,
      audience: AUDIENCE,
      algorithm: "HS256",
      expiresIn: "30d",
    });
    expect(verifyAccessToken(token, SECRET, ISSUER, AUDIENCE)).toEqual({
      valid: false,
      reason: "invalid_claims",
    });
  });
});
