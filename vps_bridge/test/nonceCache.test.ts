import { describe, expect, it } from "vitest";
import { NonceCache } from "../src/security/nonceCache";

describe("NonceCache", () => {
  it("has() is false for a nonce never added", () => {
    const cache = new NonceCache(3000);
    expect(cache.has("never-seen")).toBe(false);
  });

  it("has() is true right after add()", () => {
    const cache = new NonceCache(3000);
    cache.add("n1", 1000);
    expect(cache.has("n1", 1000)).toBe(true);
  });

  it("expires a nonce once ttlMs has fully elapsed (replay window closed)", () => {
    const cache = new NonceCache(3000);
    cache.add("n1", 1000);
    expect(cache.has("n1", 1000 + 3000)).toBe(false);
  });

  it("retains a nonce across the whole signature-acceptance window", () => {
    // The bridge accepts any envelope whose age is within +/- maxSkewMs, so
    // the window a signature stays valid for is 2 * maxSkewMs wide. Retention
    // has to span it end to end, or an envelope that arrived early (client
    // clock running fast) loses its nonce while its signature is still good
    // and replays. See WsRelayServer's nonceCache construction.
    const maxSkewMs = 3000;
    const cache = new NonceCache(maxSkewMs * 2 + 1000);

    // Envelope stamped T=10_000, arriving at the earliest accepted moment.
    const firstSeenAt = 10_000 - maxSkewMs;
    cache.add("replayed", firstSeenAt);

    // The latest moment that same signature is still accepted.
    const lastAcceptedAt = 10_000 + maxSkewMs;
    expect(cache.has("replayed", lastAcceptedAt)).toBe(true);
  });

  it("prunes in expiry order without dropping newer entries", () => {
    const cache = new NonceCache(3000);
    cache.add("old", 1000);
    cache.add("new", 3000);

    // "old" has expired, "new" has not; pruning must stop at "new".
    expect(cache.has("old", 4500)).toBe(false);
    expect(cache.has("new", 4500)).toBe(true);
  });

  it("re-adding a nonce refreshes its expiry", () => {
    const cache = new NonceCache(3000);
    cache.add("n1", 1000);
    cache.add("n1", 2000);
    expect(cache.has("n1", 4500)).toBe(true);
    expect(cache.has("n1", 5000)).toBe(false);
  });

  it("still treats a nonce as seen right up to the boundary", () => {
    const cache = new NonceCache(3000);
    cache.add("n1", 1000);
    expect(cache.has("n1", 1000 + 2999)).toBe(true);
  });

  it("prunes expired entries so memory doesn't grow unboundedly under sustained traffic", () => {
    const cache = new NonceCache(3000);
    cache.add("old", 0);
    // Querying at a much later time should both report "old" as gone and
    // drop it from the internal map (observed indirectly: re-adding "old"
    // after it should have expired must not collide with stale state).
    expect(cache.has("old", 100_000)).toBe(false);
    cache.add("old", 100_000);
    expect(cache.has("old", 100_000)).toBe(true);
  });

  it("tracks multiple distinct nonces independently", () => {
    const cache = new NonceCache(3000);
    cache.add("a", 1000);
    cache.add("b", 1000);
    expect(cache.has("a", 1000)).toBe(true);
    expect(cache.has("b", 1000)).toBe(true);
    expect(cache.has("c", 1000)).toBe(false);
  });
});
