import { afterEach, describe, expect, it, vi } from "vitest";
import { buildNewsProvider, createNewsProvider } from "../src/news/providerFactory";
import { GdeltProvider } from "../src/news/gdeltProvider";

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}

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

/**
 * The selection logic behind createNewsProvider(), exercised directly with
 * an explicit config object rather than through process.env -- config.ts
 * reads NEWS_PROVIDER/NEWS_API_KEY once at module load, so there is no way
 * to flip them per-test through the real config singleton (same constraint
 * the describe block above already works around).
 */
describe("buildNewsProvider", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("returns null for an unrecognised/unset provider", () => {
    expect(buildNewsProvider({ provider: undefined, apiKey: undefined, requestTimeoutMs: 15_000 })).toBeNull();
    expect(buildNewsProvider({ provider: "bogus", apiKey: undefined, requestTimeoutMs: 15_000 })).toBeNull();
  });

  it("wires gdelt with no calendar when NEWS_API_KEY is unset -- fetchCalendar() stays empty", async () => {
    const provider = buildNewsProvider({ provider: "gdelt", apiKey: undefined, requestTimeoutMs: 15_000 });
    expect(provider).not.toBeNull();
    await expect(provider!.fetchCalendar()).resolves.toEqual([]);
  });

  it("wires in the Finnhub calendar alongside gdelt headlines when NEWS_API_KEY is set", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { economicCalendar: [] }));
    vi.stubGlobal("fetch", fetchMock);

    const provider = buildNewsProvider({ provider: "gdelt", apiKey: "a-key", requestTimeoutMs: 15_000 });
    expect(provider).not.toBeNull();
    await provider!.fetchCalendar();

    // Proof this path actually calls out to Finnhub instead of gdelt's own
    // always-empty fetchCalendar(): the URL requested is Finnhub's, and the
    // configured key rode along as the `token` param.
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const requested = new URL(String(fetchMock.mock.calls[0][0]));
    expect(requested.hostname).toBe("finnhub.io");
    expect(requested.searchParams.get("token")).toBe("a-key");
  });
});
