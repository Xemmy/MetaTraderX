import { createHmac, timingSafeEqual } from "node:crypto";
import { canonicalize } from "./canonicalJson";

export interface SignedEnvelope {
  type: string;
  timestamp: number;
  nonce: string;
  signature: string;
  payload: unknown;
  /** Multi-account routing target; not covered by the signature (routing metadata, not trade data). */
  accountId?: string;
  /** Trade Copier mode: fan out to every connected terminal instead of routing to `accountId`. */
  broadcast?: boolean;
}

export interface VerifyResult {
  valid: boolean;
  reason?: "invalid_timestamp" | "timestamp_expired" | "signature_mismatch";
}

/**
 * Signature covers `type.timestamp.nonce.canonicalPayload` so a replayed or
 * tampered payload, type, or timestamp all invalidate the signature.
 */
export function computeSignature(
  secret: string,
  type: string,
  timestamp: number,
  nonce: string,
  payload: unknown
): string {
  const canonicalPayload = canonicalize(payload);
  const message = `${type}.${timestamp}.${nonce}.${canonicalPayload}`;
  return createHmac("sha256", secret).update(message).digest("hex");
}

export function verifySignedEnvelope(
  secret: string,
  envelope: SignedEnvelope,
  maxSkewMs: number,
  now: number = Date.now()
): VerifyResult {
  const { type, timestamp, nonce, signature, payload } = envelope;

  if (!Number.isFinite(timestamp)) {
    return { valid: false, reason: "invalid_timestamp" };
  }

  const age = now - timestamp;
  if (age > maxSkewMs || age < -maxSkewMs) {
    return { valid: false, reason: "timestamp_expired" };
  }

  const expected = computeSignature(secret, type, timestamp, nonce, payload);

  const expectedBuf = Buffer.from(expected, "hex");
  const actualBuf = Buffer.from(signature ?? "", "hex");
  if (expectedBuf.length !== actualBuf.length || !timingSafeEqual(expectedBuf, actualBuf)) {
    return { valid: false, reason: "signature_mismatch" };
  }

  return { valid: true };
}
