import { describe, expect, it } from "vitest";
import { IdempotencyCache } from "../src/security/idempotencyCache";

describe("IdempotencyCache", () => {
  it("get() is undefined for a key never recorded", () => {
    expect(new IdempotencyCache(1000, 10).get("k", 0)).toBeUndefined();
  });

  it("returns the recorded frame within the TTL", () => {
    const cache = new IdempotencyCache(1000, 10);
    cache.set("k", "ack", 0);
    expect(cache.get("k", 999)).toBe("ack");
  });

  it("expires a key once the TTL has fully elapsed", () => {
    const cache = new IdempotencyCache(1000, 10);
    cache.set("k", "ack", 0);
    expect(cache.get("k", 1000)).toBeUndefined();
    expect(cache.size).toBe(0);
  });

  it("evicts the oldest entry once maxEntries is reached", () => {
    const cache = new IdempotencyCache(1000, 2);
    cache.set("a", "1", 0);
    cache.set("b", "2", 1);
    cache.set("c", "3", 2);
    expect(cache.get("a", 2)).toBeUndefined();
    expect(cache.get("b", 2)).toBe("2");
    expect(cache.get("c", 2)).toBe("3");
  });

  it("re-recording a key refreshes its expiry and order", () => {
    const cache = new IdempotencyCache(1000, 10);
    cache.set("a", "1", 0);
    cache.set("b", "2", 100);
    cache.set("a", "1b", 500);
    expect(cache.get("b", 1100)).toBeUndefined();
    expect(cache.get("a", 1100)).toBe("1b");
  });

  it("tolerates the clock moving backwards without expiring anything", () => {
    const cache = new IdempotencyCache(1000, 10);
    cache.set("k", "ack", 5000);
    expect(cache.get("k", 4000)).toBe("ack");
  });
});
