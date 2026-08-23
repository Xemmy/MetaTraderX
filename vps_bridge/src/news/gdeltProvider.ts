import type { CalendarEventPayload, HeadlinePayload } from "../schemas/types";
import { NewsProvider, NewsProviderError, narrowHeadline } from "./newsProvider";

const GDELT_DOC_API_URL = "https://api.gdeltproject.org/api/v2/doc/doc";

// Broad financial/markets query -- deliberately not filtered to any one
// currency or symbol here. docs/NEWS_FEED_PLAN.md's "Filtering location"
// decision puts exposure-based filtering on the app, not the bridge, so
// this fetches one broad feed for every trader regardless of what they
// hold, and the app narrows it per account.
const HEADLINES_QUERY = "(forex OR markets OR \"central bank\" OR inflation OR \"interest rate\")";
const MAX_RECORDS = 75;

/**
 * Headlines-only adapter over GDELT's DOC 2.0 API -- a free, keyless,
 * publicly documented research API (the GDELT Project), chosen specifically
 * because docs/NEWS_FEED_PLAN.md says "keyless and free is strongly
 * preferred" and "the bridge must run fully unconfigured" otherwise. No
 * NEWS_API_KEY is read or required by this adapter.
 *
 * fetchCalendar() returns an empty array: no economic-calendar vendor is
 * wired up in this pass. Every constraint in docs/NEWS_FEED_PLAN.md's "Data
 * source" section pointed at a keyed vendor for that half (Finnhub, Trading
 * Economics, FMP -- none genuinely keyless), and this session had no
 * network access to verify any one of their response shapes against live
 * docs before writing a parser for it (CLAUDE.md's "no hallucinated
 * schemas" directive). Wiring a real calendar vendor is the natural next
 * step; see docs/NEWS_FEED_PLAN.md's status note for the same caveat spelled
 * out for an operator deciding whether to enable this.
 *
 * IMPORTANT -- verification status: the query parameters and JSON field
 * names below (`articles[].title/url/seendate/domain`) are reconstructed
 * from public documentation of the GDELT DOC 2.0 API, not confirmed against
 * a live response in this session (outbound network access to
 * gdeltproject.org was unavailable in this container). `narrowHeadline`
 * drops anything that doesn't match, so a wrong field name here degrades to
 * zero headlines rather than a crash or garbage on the wire -- but confirm
 * this adapter against a live response before relying on it.
 */
export class GdeltProvider implements NewsProvider {
  constructor(private readonly requestTimeoutMs: number) {}

  async fetchCalendar(): Promise<CalendarEventPayload[]> {
    return [];
  }

  async fetchHeadlines(): Promise<HeadlinePayload[]> {
    const url = new URL(GDELT_DOC_API_URL);
    url.searchParams.set("query", HEADLINES_QUERY);
    url.searchParams.set("mode", "artlist");
    url.searchParams.set("maxrecords", String(MAX_RECORDS));
    url.searchParams.set("format", "json");
    url.searchParams.set("sort", "datedesc");

    let response: Response;
    try {
      response = await fetch(url, { signal: AbortSignal.timeout(this.requestTimeoutMs) });
    } catch (error) {
      throw new NewsProviderError("Could not reach the GDELT DOC API", error);
    }

    if (!response.ok) {
      const bodyText = await response.text().catch(() => "");
      throw new NewsProviderError(`GDELT DOC API returned ${response.status}`, bodyText);
    }

    let body: unknown;
    try {
      body = await response.json();
    } catch (error) {
      throw new NewsProviderError("GDELT DOC API returned a non-JSON response", error);
    }

    const articles = extractArticles(body);
    if (articles === null) {
      throw new NewsProviderError("GDELT DOC API response did not contain an articles array", body);
    }

    const headlines: HeadlinePayload[] = [];
    for (const article of articles) {
      const headline = narrowHeadline(mapArticle(article));
      if (headline) headlines.push(headline);
    }
    return headlines;
  }
}

function extractArticles(body: unknown): unknown[] | null {
  if (typeof body !== "object" || body === null || !("articles" in body)) return null;
  const articles = (body as { articles: unknown }).articles;
  return Array.isArray(articles) ? articles : null;
}

/** Maps GDELT's own field names onto narrowHeadline's generic {at, source, title, url} shape. */
function mapArticle(article: unknown): unknown {
  if (typeof article !== "object" || article === null) return article;
  const a = article as Record<string, unknown>;
  return {
    at: parseGdeltDate(a.seendate),
    source: typeof a.domain === "string" ? a.domain : "",
    title: a.title,
    url: a.url,
  };
}

/** GDELT's `seendate` is "YYYYMMDDTHHMMSSZ" -- reformat into an ISO string Date can parse. */
function parseGdeltDate(raw: unknown): number {
  if (typeof raw !== "string" || raw.length < 15) return NaN;
  const iso = `${raw.slice(0, 4)}-${raw.slice(4, 6)}-${raw.slice(6, 8)}T${raw.slice(9, 11)}:${raw.slice(11, 13)}:${raw.slice(13, 15)}Z`;
  const ms = Date.parse(iso);
  return Number.isFinite(ms) ? ms : NaN;
}
