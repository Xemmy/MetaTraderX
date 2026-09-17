import { afterEach, describe, expect, it, vi } from "vitest";
import { FinnhubCalendarProvider } from "../src/news/finnhubCalendarProvider";
import { NewsProviderError } from "../src/news/newsProvider";

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}

describe("FinnhubCalendarProvider", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("requests /calendar/economic with the API key and a from/to date range", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { economicCalendar: [] }));
    vi.stubGlobal("fetch", fetchMock);

    const provider = new FinnhubCalendarProvider("test-key", 15_000);
    await provider.fetchCalendar();

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url] = fetchMock.mock.calls[0];
    const requested = new URL(String(url));
    expect(requested.origin + requested.pathname).toBe("https://finnhub.io/api/v1/calendar/economic");
    expect(requested.searchParams.get("token")).toBe("test-key");
    expect(requested.searchParams.get("from")).toMatch(/^\d{4}-\d{2}-\d{2}$/);
    expect(requested.searchParams.get("to")).toMatch(/^\d{4}-\d{2}-\d{2}$/);
    expect(requested.searchParams.get("from")! < requested.searchParams.get("to")!).toBe(true);
  });

  it("maps a well-formed event into a CalendarEventPayload, normalising the country to a currency", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse(200, {
          economicCalendar: [
            {
              time: "2024-01-15 13:30:00",
              country: "US",
              event: "CPI m/m",
              impact: "high",
              actual: "0.3%",
              estimate: "0.2%",
              prev: "0.1%",
            },
          ],
        })
      )
    );

    const provider = new FinnhubCalendarProvider("test-key", 15_000);
    const events = await provider.fetchCalendar();

    expect(events).toEqual([
      {
        at: Date.UTC(2024, 0, 15, 13, 30, 0),
        currency: "USD",
        title: "CPI m/m",
        impact: "high",
        actual: "0.3%",
        forecast: "0.2%",
        previous: "0.1%",
      },
    ]);
  });

  it("drops an event whose country does not map to a known currency, rather than passing through garbage", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse(200, {
          economicCalendar: [
            { time: "2024-01-15 13:30:00", country: "Wakanda", event: "Vibranium output", impact: "low" },
            { time: "2024-01-15 14:00:00", country: "JP", event: "Trade balance", impact: "low" },
          ],
        })
      )
    );

    const provider = new FinnhubCalendarProvider("test-key", 15_000);
    const events = await provider.fetchCalendar();
    expect(events).toHaveLength(1);
    expect(events[0].currency).toBe("JPY");
  });

  it("throws NewsProviderError on a non-2xx response", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(401, { error: "invalid token" })));
    const provider = new FinnhubCalendarProvider("bad-key", 15_000);
    await expect(provider.fetchCalendar()).rejects.toThrow(NewsProviderError);
  });

  it("throws NewsProviderError when fetch itself rejects (network failure, timeout)", async () => {
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new Error("timed out")));
    const provider = new FinnhubCalendarProvider("test-key", 15_000);
    await expect(provider.fetchCalendar()).rejects.toThrow(NewsProviderError);
  });

  it("throws NewsProviderError on a non-JSON response body", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response("not json", { status: 200 })));
    const provider = new FinnhubCalendarProvider("test-key", 15_000);
    await expect(provider.fetchCalendar()).rejects.toThrow(NewsProviderError);
  });

  it("throws NewsProviderError when the response has no economicCalendar array", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(200, { notIt: [] })));
    const provider = new FinnhubCalendarProvider("test-key", 15_000);
    await expect(provider.fetchCalendar()).rejects.toThrow(NewsProviderError);
  });
});
