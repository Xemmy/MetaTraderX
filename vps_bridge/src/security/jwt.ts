import jwt from "jsonwebtoken";

export interface AccessTokenClaims {
  /** Device/pairing identifier -- purely descriptive, not used for routing (that's still accountId/broadcast, unrelated to auth). */
  sub: string;
  /**
   * Which MT5 account_ids this device may see and command.
   *
   * Absent (the default, and what every token minted before this existed
   * looks like) means unrestricted -- the bridge relays every account's
   * telemetry to it, which is the correct behaviour for the single-trader
   * deployment this system is built around and stays backward compatible.
   *
   * Set it at issue time (`issue-token --accounts a,b`) when more than one
   * person's device connects to the same bridge: without it, every paired
   * device receives every account's balance, positions and P&L, since
   * broadcasts are tagged with an accountId for client-side filtering rather
   * than being filtered server-side.
   */
  accounts?: string[];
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

    // A present-but-malformed `accounts` claim is rejected rather than
    // ignored: silently falling back to "unrestricted" would turn a scoping
    // mistake into full access to every account, which is the exact opposite
    // of what whoever set the claim intended.
    const rawAccounts = (decoded as { accounts?: unknown }).accounts;
    let accounts: string[] | undefined;
    if (rawAccounts !== undefined) {
      if (!Array.isArray(rawAccounts) || !rawAccounts.every((a): a is string => typeof a === "string" && a.length > 0)) {
        return { valid: false, reason: "invalid_claims" };
      }
      accounts = rawAccounts;
    }

    return { valid: true, claims: { sub: decoded.sub, accounts } };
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
  expiresInDays: number,
  /** Optional account scope for this device -- see AccessTokenClaims.accounts. Omit for an unrestricted token. */
  accounts?: readonly string[]
): string {
  const claims = accounts && accounts.length > 0 ? { accounts: [...accounts] } : {};
  return jwt.sign(claims, secret, {
    subject,
    issuer,
    audience,
    algorithm: "HS256",
    expiresIn: `${expiresInDays}d`,
  });
}
