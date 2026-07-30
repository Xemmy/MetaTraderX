import jwt from "jsonwebtoken";

export interface AccessTokenClaims {
  /** Device/pairing identifier -- purely descriptive, not used for routing (that's still accountId/broadcast, unrelated to auth). */
  sub: string;
}

export interface VerifyTokenResult {
  valid: boolean;
  claims?: AccessTokenClaims;
  reason?: "missing_token" | "malformed_token" | "expired" | "invalid_signature" | "invalid_claims";
}

/**
 * Verifies a bearer token presented on the WSS handshake (Phase 8: "JWT
 * authentication on the Node VPS WebSocket server"). This gates the
 * CONNECTION itself -- it says nothing about any individual command, which
 * is what per-message HMAC signing (security/hmac.ts) continues to cover,
 * unconditionally, for every payload after the socket is open.
 */
export function verifyAccessToken(
  token: string | undefined,
  secret: string,
  issuer: string,
  audience: string
): VerifyTokenResult {
  if (!token) {
    return { valid: false, reason: "missing_token" };
  }
  try {
    const decoded = jwt.verify(token, secret, { algorithms: ["HS256"], issuer, audience });
    if (typeof decoded !== "object" || decoded === null || typeof decoded.sub !== "string" || decoded.sub.length === 0) {
      return { valid: false, reason: "invalid_claims" };
    }
    return { valid: true, claims: { sub: decoded.sub } };
  } catch (err) {
    if (err instanceof jwt.TokenExpiredError) {
      return { valid: false, reason: "expired" };
    }
    if (err instanceof jwt.JsonWebTokenError) {
      return { valid: false, reason: "invalid_signature" };
    }
    return { valid: false, reason: "malformed_token" };
  }
}

/**
 * Mints a bearer token for one paired device -- used by
 * scripts/issue-token.ts, the out-of-band provisioning step (same manual
 * "copy this value into the app's setup screen" flow HMAC_SECRET already
 * uses; there is no in-app login/pairing endpoint).
 */
export function issueAccessToken(
  subject: string,
  secret: string,
  issuer: string,
  audience: string,
  expiresInDays: number
): string {
  return jwt.sign({}, secret, {
    subject,
    issuer,
    audience,
    algorithm: "HS256",
    expiresIn: `${expiresInDays}d`,
  });
}
