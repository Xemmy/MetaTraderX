import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { newsCache } from "../src/news/newsCache";
import { config } from "../src/config";

const NOW = 1_700_000_000_000;
const event = { at: NOW, currency: "USD", title: "CPI", impact: "high" as const };
const headline = { at: NOW, source: "Wire", title: "Headline", url: "https://example.com" };

describe("newsCache", () => {
  beforeEach(() => {
    newsCache.clear();
    vi.useFakeTimers();
    vi.setSystemTime(1_700_000_000_000);
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("reports unavailable and empty before anything is ever fetched", () => {
    const result = newsCache.get();
    expect(result).toEqual({ fetchedAt: 0, stale: false, available: false, events: [], headlines: [] });
  });

  it("reports available and fresh right after set()", () => {
    newsCache.set([event], [headline]);
    const result = newsCache.get();
    expect(result.available).toBe(true);
    expect(result.stale).toBe(false);
    expect(result.events).toEqual([event]);
    expect(result.headlines).toEqual([headline]);
    expect(result.fetchedAt).toBe(1_700_000_000_000);
  });

  it("flags stale once older than config.news.staleAfterMs, without dropping the data", () => {
    newsCache.set([event], [headline]);
    vi.advanceTimersByTime(config.news.staleAfterMs + 1);

    const result = newsCache.get();
    expect(result.available).toBe(true);
    expect(result.stale).toBe(true);
    expect(result.events).toEqual([event]);
    expect(result.headlines).toEqual([headline]);
  });

  it("stays fresh just under the staleness window", () => {
    newsCache.set([event], [headline]);
    vi.advanceTimersByTime(config.news.staleAfterMs - 1);
    expect(newsCache.get().stale).toBe(false);
  });

  it("re-narrows on set(), dropping anything a careless caller passed in unvalidated (defense in depth)", () => {
    const malformed = { at: NaN, currency: "USD", title: "bad", impact: "high" as const };
    newsCache.set([event, malformed], [headline]);
    expect(newsCache.get().events).toEqual([event]);
  });

  it("clear() resets to the never-fetched state", () => {
    newsCache.set([event], [headline]);
    newsCache.clear();
    expect(newsCache.get().available).toBe(false);
  });

  describe("headline accumulation (the whole-month feed)", () => {
    it("accumulates headlines across set() calls instead of replacing them", () => {
      const first = { at: NOW, source: "Wire", title: "First", url: "https://example.com/1" };
      const second = { at: NOW, source: "Wire", title: "Second", url: "https://example.com/2" };

      newsCache.set([], [first]);
      newsCache.set([], [second]);

      const headlines = newsCache.get().headlines;
      expect(headlines).toHaveLength(2);
      expect(headlines.map((h) => h.url).sort()).toEqual(["https://example.com/1", "https://example.com/2"]);
    });

    it("dedupes by url, with the latest set() call's copy winning", () => {
      const original = { at: NOW, source: "Wire", title: "Old title", url: "https://example.com/1" };
      const updated = { at: NOW + 1000, source: "Wire", title: "Updated title", url: "https://example.com/1" };

      newsCache.set([], [original]);
      newsCache.set([], [updated]);

      const headlines = newsCache.get().headlines;
      expect(headlines).toHaveLength(1);
      expect(headlines[0]).toEqual(updated);
    });

    it("drops a headline once it is older than the 30-day retention window", () => {
      newsCache.set([], [headline]);
      vi.setSystemTime(NOW + 30 * 24 * 60 * 60 * 1000 + 1);

      // A no-op refresh (nothing new this poll) still prunes what's aged out.
      newsCache.set([], []);
      expect(newsCache.get().headlines).toEqual([]);
    });

    it("keeps a headline that is just under the retention window", () => {
      newsCache.set([], [headline]);
      vi.setSystemTime(NOW + 30 * 24 * 60 * 60 * 1000 - 1);

      newsCache.set([], []);
      expect(newsCache.get().headlines).toEqual([headline]);
    });

    it("caps stored headlines at 500, keeping the newest", () => {
      const bulk = Array.from({ length: 505 }, (_, i) => ({
        at: NOW - i * 1000,
        source: "Wire",
        title: `Headline ${i}`,
        url: `https://example.com/${i}`,
      }));

      newsCache.set([], bulk);

      const headlines = newsCache.get().headlines;
      expect(headlines).toHaveLength(500);
      // The 500 newest (lowest `i`, since `at` counts down) survive; the
      // oldest 5 (i = 500..504) are dropped.
      expect(headlines.some((h) => h.url === "https://example.com/499")).toBe(true);
      expect(headlines.some((h) => h.url === "https://example.com/504")).toBe(false);
    });

    it("does NOT accumulate calendar events -- each set() replaces them outright", () => {
      const first = { at: NOW, currency: "USD", title: "First event", impact: "high" as const };
      const second = { at: NOW, currency: "EUR", title: "Second event", impact: "medium" as const };

      newsCache.set([first], []);
      newsCache.set([second], []);

      expect(newsCache.get().events).toEqual([second]);
    });
  });
});
