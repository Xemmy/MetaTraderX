/**
 * Single-execution guard for the app's offline command queue.
 *
 * The app tags each logical command with a `msgId` that stays the same
 * across every retransmission, while each retry is re-signed with a fresh
 * timestamp and nonce (so it clears the freshness window and NonceCache).
 * That means NonceCache alone cannot tell a retry from a new command: this
 * cache remembers which msgIds were already ACKed and holds the ACK frame,
 * so a duplicate is answered with the original ACK instead of being
 * executed a second time (e.g. the connection dropped after delivery but
 * before the app saw the ACK).
 *
 * Only ACKs are stored. A rejected command (guard, TERMINAL_NOT_CONNECTED,
 * ...) must be re-evaluated on retry, never turned into a cached success.
 *
 * Bounded both ways: entries expire after `ttlMs`, and the oldest are
 * evicted once `maxEntries` is reached. Like NonceCache, every entry gets
 * the same TTL, so Map insertion order is expiry order and prune() stops at
 * the first live entry.
 *
 * In-memory only: a bridge restart forgets every msgId. The window this
 * covers (a reconnect after a dropped ACK) is far shorter than a restart
 * cycle, and the EA's own position state is the backstop after one.
 */
export class IdempotencyCache {
  private readonly entries = new Map<string, { expiresAt: number; frame: string }>();
  private lastPrunedAt = 0;

  constructor(
    private readonly ttlMs: number,
    private readonly maxEntries: number
  ) {}

  /** The ACK frame recorded for `key`, or undefined if it was never ACKed (or has expired). */
  get(key: string, now: number = Date.now()): string | undefined {
    this.prune(now);
    return this.entries.get(key)?.frame;
  }

  set(key: string, frame: string, now: number = Date.now()): void {
    this.prune(now);
    // Delete first so a re-recorded key moves to the back of the insertion
    // order, keeping that order aligned with expiry order.
    this.entries.delete(key);
    while (this.entries.size >= this.maxEntries) {
      const oldest = this.entries.keys().next();
      if (oldest.done) break;
      this.entries.delete(oldest.value);
    }
    this.entries.set(key, { expiresAt: now + this.ttlMs, frame });
  }

  get size(): number {
    return this.entries.size;
  }

  private prune(now: number): void {
    // Clock moved backwards: ordering is still valid, nothing to expire yet.
    if (now < this.lastPrunedAt) {
      this.lastPrunedAt = now;
      return;
    }
    this.lastPrunedAt = now;

    for (const [key, entry] of this.entries) {
      if (entry.expiresAt > now) break;
      this.entries.delete(key);
    }
  }
}
