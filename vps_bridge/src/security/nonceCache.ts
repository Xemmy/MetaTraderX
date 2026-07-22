/**
 * Bounded replay-protection cache. Nonces expire after `ttlMs` (the same
 * window used for HMAC timestamp freshness), so memory usage stays flat
 * under sustained traffic instead of growing unboundedly.
 */
export class NonceCache {
  private readonly seen = new Map<string, number>();

  constructor(private readonly ttlMs: number) {}

  has(nonce: string, now: number = Date.now()): boolean {
    this.prune(now);
    return this.seen.has(nonce);
  }

  add(nonce: string, now: number = Date.now()): void {
    this.seen.set(nonce, now + this.ttlMs);
  }

  private prune(now: number): void {
    for (const [nonce, expiresAt] of this.seen) {
      if (expiresAt <= now) {
        this.seen.delete(nonce);
      }
    }
  }
}
