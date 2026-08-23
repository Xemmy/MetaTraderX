import { afterEach, describe, expect, it, vi } from "vitest";
import { GdeltProvider } from "../src/news/gdeltProvider";
import { NewsProviderError } from "../src/news/newsProvider";

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}

describe("GdeltProvider", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("fetchCalendar always returns empty -- no calendar vendor is wired up in this provider", async () => {
    const provider = new GdeltProvider(15_000);
    await expect(provider.fetchCalendar()).resolves.toEqual([]);
  });

  it("requests the DOC 2.0 API with no API key (keyless by design)", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { articles: [] }));
    vi.stubGlobal("fetch", fetchMock);

    const provider = new GdeltProvider(15_000);
    await provider.fetchHeadlines();

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url] = fetchMock.mock.calls[0];
    const requested = new URL(String(url));
    expect(requested.origin + requested.pathname).toBe("https://api.gdeltproject.org/api/v2/doc/doc");
    expect(requested.searchParams.get("format")).toBe("json");
    expect(requested.searchParams.has("apikey")).toBe(false);
  });

  it("maps a well-formed article into a HeadlinePayload", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse(200, {
          articles: [
            {
              url: "https://example.com/article",
              title: "Fed holds rates steady",
              seendate: "20240115T143000Z",
              domain: "example.com",
            },
          ],
        })
      )
    );

    const provider = new GdeltProvider(15_000);
    const headlines = await provider.fetchHeadlines();

    expect(headlines).toEqual([
      {
        at: Date.UTC(2024, 0, 15, 14, 30, 0),
        source: "example.com",
        title: "Fed holds rates steady",
        url: "https://example.com/article",
      },
    ]);
  });

  it("drops an article missing a usable field rather than throwing", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse(200, {
          articles: [
            { url: "https://example.com/a", title: "Good one", seendate: "20240115T143000Z", domain: "example.com" },
            { url: "not a url", title: "Bad url", seendate: "20240115T143000Z", domain: "example.com" },
            { title: "No url at all", seendate: "20240115T143000Z", domain: "example.com" },
          ],
        })
      )
    );

    const provider = new GdeltProvider(15_000);
    const headlines = await provider.fetchHeadlines();
    expect(headlines).toHaveLength(1);
    expect(headlines[0].title).toBe("Good one");
  });

  it("throws NewsProviderError on a non-2xx response", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(500, {})));
    const provider = new GdeltProvider(15_000);
    await expect(provider.fetchHeadlines()).rejects.toThrow(NewsProviderError);
  });

  it("throws NewsProviderError when fetch itself rejects (network failure, timeout)", async () => {
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new Error("timed out")));
    const provider = new GdeltProvider(15_000);
    await expect(provider.fetchHeadlines()).rejects.toThrow(NewsProviderError);
  });

  it("throws NewsProviderError on a non-JSON response body", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response("not json", { status: 200 })));
    const provider = new GdeltProvider(15_000);
    await expect(provider.fetchHeadlines()).rejects.toThrow(NewsProviderError);
  });

  it("throws NewsProviderError when the response has no articles array", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(200, { notArticles: [] })));
    const provider = new GdeltProvider(15_000);
    await expect(provider.fetchHeadlines()).rejects.toThrow(NewsProviderError);
  });
});
