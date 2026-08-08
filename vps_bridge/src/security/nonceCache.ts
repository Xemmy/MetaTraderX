/**
 * Bounded replay-protection cache. Nonces expire after `ttlMs`, so memory
 * usage stays flat under sustained traffic instead of growing unboundedly.
 *
 * `ttlMs` must cover the entire window over which a signature is still
 * accepted, not just the clock skew -- see WsRelayServer's nonceCache field
 * for why the two differ by a factor of two.
 */
export class NonceCache {
  private readonly seen = new Map<string, number>();

  /**
   * Insertion order in a JS Map is also expiry order here: every entry gets
   * the same fixed `ttlMs`, so the oldest entry is always the first to
   * expire. That lets prune() stop at the first live entry instead of
   * walking the whole map, which matters because this runs on the hot path
   * of every single command.
   */
  private lastPrunedAt = 0;

  constructor(private readonly ttlMs: number) {}

  has(nonce: string, now: number = Date.now()): boolean {
    this.prune(now);
    return this.seen.has(nonce);
  }

  add(nonce: string, now: number = Date.now()): void {
    // Delete first so a re-added nonce moves to the back of the insertion
    // order, keeping that order aligned with expiry order for prune().
    this.seen.delete(nonce);
    this.seen.set(nonce, now + this.ttlMs);
  }

  private prune(now: number): void {
    // Clock moved backwards (manual set, NTP step): the cached ordering is
    // still valid, there is just nothing to expire yet.
    if (now < this.lastPrunedAt) {
      this.lastPrunedAt = now;
      return;
    }
    this.lastPrunedAt = now;

    for (const [nonce, expiresAt] of this.seen) {
      // Entries are in expiry order, so the first live one ends the sweep.
      if (expiresAt > now) break;
      this.seen.delete(nonce);
    }
  }
}
