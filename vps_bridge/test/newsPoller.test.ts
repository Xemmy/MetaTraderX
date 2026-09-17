import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { NewsPoller } from "../src/news/newsPoller";
import { newsCache } from "../src/news/newsCache";
import { NewsProvider } from "../src/news/newsProvider";
import { config } from "../src/config";

// `at` must be "recent" relative to real wall-clock time, not an arbitrary
// placeholder: newsCache.ts's headline accumulation prunes anything past
// its 30-day retention window, and this file's beforeEach installs fake
// timers WITHOUT pinning a system time, so Date.now() inside a test is the
// real time at that moment -- an epoch-adjacent timestamp would be pruned
// on the very first set() call.
const event = { at: 1, currency: "USD", title: "CPI", impact: "high" as const };
const headline = { at: Date.now(), source: "Wire", title: "Headline", url: "https://example.com" };

function mockProvider(overrides: Partial<NewsProvider> = {}): NewsProvider {
  return {
    fetchCalendar: vi.fn().mockResolvedValue([event]),
    fetchHeadlines: vi.fn().mockResolvedValue([headline]),
    ...overrides,
  };
}

describe("NewsPoller", () => {
  let poller: NewsPoller | undefined;

  beforeEach(() => {
    newsCache.clear();
    vi.useFakeTimers();
  });

  afterEach(() => {
    poller?.stop();
    vi.useRealTimers();
  });

  it("fetches immediately on start(), without waiting a full interval", async () => {
    const provider = mockProvider();
    poller = new NewsPoller(provider);
    poller.start();
    await vi.waitFor(() => expect(newsCache.get().available).toBe(true));
    expect(provider.fetchCalendar).toHaveBeenCalledTimes(1);
    expect(provider.fetchHeadlines).toHaveBeenCalledTimes(1);
  });

  it("refetches on the configured interval", async () => {
    const provider = mockProvider();
    poller = new NewsPoller(provider);
    poller.start();
    await vi.waitFor(() => expect(provider.fetchHeadlines).toHaveBeenCalledTimes(1));

    await vi.advanceTimersByTimeAsync(config.news.refreshIntervalMs);
    expect(provider.fetchHeadlines).toHaveBeenCalledTimes(2);
  });

  it("stop() cancels the interval -- no further fetches happen", async () => {
    const provider = mockProvider();
    poller = new NewsPoller(provider);
    poller.start();
    await vi.waitFor(() => expect(provider.fetchHeadlines).toHaveBeenCalledTimes(1));

    poller.stop();
    await vi.advanceTimersByTimeAsync(config.news.refreshIntervalMs * 3);
    expect(provider.fetchHeadlines).toHaveBeenCalledTimes(1);
  });

  it("start() is idempotent -- calling it twice does not double the interval", async () => {
    const provider = mockProvider();
    poller = new NewsPoller(provider);
    poller.start();
    poller.start();
    await vi.waitFor(() => expect(provider.fetchHeadlines).toHaveBeenCalledTimes(1));

    await vi.advanceTimersByTimeAsync(config.news.refreshIntervalMs);
    expect(provider.fetchHeadlines).toHaveBeenCalledTimes(2);
  });

  it("one source failing keeps the other side's previous reading rather than blanking it", async () => {
    const provider = mockProvider();
    poller = new NewsPoller(provider);
    poller.start();
    await vi.waitFor(() => expect(newsCache.get().available).toBe(true));
    expect(newsCache.get().events).toEqual([event]);

    const failingCalendar = mockProvider({ fetchCalendar: vi.fn().mockRejectedValue(new Error("vendor down")) });
    poller.stop();
    poller = new NewsPoller(failingCalendar);
    poller.start();
    await vi.waitFor(() => expect(failingCalendar.fetchHeadlines).toHaveBeenCalledTimes(1));

    // Calendar fetch failed, so the events array should still hold the
    // previous successful reading, not be emptied.
    expect(newsCache.get().events).toEqual([event]);
    expect(newsCache.get().headlines).toEqual([headline]);
  });

  it("both sources failing leaves the previous cache untouched entirely", async () => {
    const good = mockProvider();
    poller = new NewsPoller(good);
    poller.start();
    await vi.waitFor(() => expect(newsCache.get().available).toBe(true));
    const before = newsCache.get();

    poller.stop();
    const bothFail = mockProvider({
      fetchCalendar: vi.fn().mockRejectedValue(new Error("down")),
      fetchHeadlines: vi.fn().mockRejectedValue(new Error("down")),
    });
    poller = new NewsPoller(bothFail);
    poller.start();
    await vi.waitFor(() => expect(bothFail.fetchHeadlines).toHaveBeenCalledTimes(1));

    expect(newsCache.get()).toEqual(before);
  });

  it("never crashes the process when a fetch rejects -- errors are caught, not thrown", async () => {
    const provider = mockProvider({
      fetchCalendar: vi.fn().mockRejectedValue(new Error("boom")),
      fetchHeadlines: vi.fn().mockRejectedValue(new Error("boom")),
    });
    poller = new NewsPoller(provider);
    expect(() => poller?.start()).not.toThrow();
    await vi.waitFor(() => expect(provider.fetchHeadlines).toHaveBeenCalledTimes(1));
  });
});
