import { describe, expect, it } from "vitest";
import { createNewsProvider } from "../src/news/providerFactory";
import { GdeltProvider } from "../src/news/gdeltProvider";

/**
 * Mirrors src/assistant/providerFactory.ts's own untested-elsewhere
 * env-var switch: this test suite's environment sets no NEWS_PROVIDER
 * (vitest.config.ts's `test.env` only sets TCP_HOST/TCP_PORT), so
 * config.news.provider is the real unconfigured default here -- exactly
 * the state GET_NEWS answers NEWS_UNAVAILABLE for (wsServer.ts's
 * sendNewsFeed).
 */
describe("createNewsProvider", () => {
  it("returns null when NEWS_PROVIDER is unset -- the bridge runs fine unconfigured", () => {
    expect(createNewsProvider()).toBeNull();
  });
});

describe("GdeltProvider (constructibility)", () => {
  it("can be constructed with no API key -- it is keyless by design", () => {
    expect(() => new GdeltProvider(15_000)).not.toThrow();
  });
});
