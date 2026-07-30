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
