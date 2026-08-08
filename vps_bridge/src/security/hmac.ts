import { createHmac, timingSafeEqual } from "node:crypto";
import { canonicalize } from "./canonicalJson";

export interface SignedEnvelope {
  type: string;
  timestamp: number;
  nonce: string;
  signature: string;
  payload: unknown;
  /** Multi-account routing target. Covered by the signature -- see computeSignature. */
  accountId?: string;
  /** Trade Copier mode: fan out to every connected terminal instead of routing to `accountId`. Covered by the signature. */
  broadcast?: boolean;
}

/**
 * Rendering of the routing fields inside the signed message.
 *
 * An absent `accountId` must produce a different string from any real one
 * (hence the empty slot rather than omitting the separator), and `broadcast`
 * is normalized to "1"/"0" so a client sending `false` and one omitting it
 * sign identically -- both mean "not a broadcast".
 */
function routingSegment(accountId: string | undefined, broadcast: boolean | undefined): string {
  return `${accountId ?? ""}.${broadcast === true ? "1" : "0"}`;
}

export interface VerifyResult {
  valid: boolean;
  reason?: "invalid_timestamp" | "timestamp_expired" | "signature_mismatch";
}

/**
 * Signature covers
 * `type.timestamp.nonce.accountId.broadcast.canonicalPayload`, so a replayed
 * or tampered payload, type, timestamp, or ROUTING TARGET all invalidate it.
 *
 * The routing fields were originally left out as "routing metadata, not
 * trade data". They are trade data: `accountId` decides which real-money
 * account receives an order, and `broadcast` turns one order into an order
 * on every connected terminal at once. Anyone able to alter a frame in
 * flight could retarget a signed order to a different account or fan it out
 * account-wide without touching the payload the signature protected. The
 * payload is signed precisely because transport security alone was judged
 * insufficient; the same reasoning applies to where it is being sent.
 *
 * WIRE-BREAKING: a client signing the old five-part message will fail
 * verification here. Bridge and app must be deployed together.
 */
export function computeSignature(
  secret: string,
  type: string,
  timestamp: number,
  nonce: string,
  payload: unknown,
  accountId?: string,
  broadcast?: boolean
): string {
  const canonicalPayload = canonicalize(payload);
  const message = `${type}.${timestamp}.${nonce}.${routingSegment(accountId, broadcast)}.${canonicalPayload}`;
  return createHmac("sha256", secret).update(message).digest("hex");
}

export function verifySignedEnvelope(
  secret: string,
  envelope: SignedEnvelope,
  maxSkewMs: number,
  now: number = Date.now()
): VerifyResult {
  const { type, timestamp, nonce, signature, payload, accountId, broadcast } = envelope;

  if (!Number.isFinite(timestamp)) {
    return { valid: false, reason: "invalid_timestamp" };
  }

  const age = now - timestamp;
  if (age > maxSkewMs || age < -maxSkewMs) {
    return { valid: false, reason: "timestamp_expired" };
  }

  const expected = computeSignature(secret, type, timestamp, nonce, payload, accountId, broadcast);

  const expectedBuf = Buffer.from(expected, "hex");
  const actualBuf = Buffer.from(signature ?? "", "hex");
  if (expectedBuf.length !== actualBuf.length || !timingSafeEqual(expectedBuf, actualBuf)) {
    return { valid: false, reason: "signature_mismatch" };
  }

  return { valid: true };
}
