import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { newsCache } from "../src/news/newsCache";
import { config } from "../src/config";

const event = { at: 1, currency: "USD", title: "CPI", impact: "high" as const };
const headline = { at: 1, source: "Wire", title: "Headline", url: "https://example.com" };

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
});
