import type { CalendarEventPayload } from "../schemas/types";
import { NewsProviderError, narrowCalendarEvent } from "./newsProvider";

const FINNHUB_CALENDAR_URL = "https://finnhub.io/api/v1/calendar/economic";
const DAY_MS = 24 * 60 * 60 * 1000;

// Recent-past window: a fired event needs its `actual` value populated
// (docs/NEWS_FEED_PLAN.md's calendar row spec -- "actual/forecast/previous
// when the event has fired"), and PAST_DAYS is short because a week-old CPI
// print is no longer "what's about to move price". Forward window: the
// whole point of wiring this vendor in is a full month of scheduled events
// ahead, not just whatever the current calendar month happens to have left
// in it, so FUTURE_DAYS is a rolling 30 days from every poll rather than
// "through the end of this month".
const PAST_DAYS = 5;
const FUTURE_DAYS = 30;

// Finnhub's `country` field representation (ISO alpha-2, alpha-3, or full
// name -- unverified, see this file's IMPORTANT note below) is normalised
// into the currency codes the app's exposure filter already targets
// (symbol_currency.dart's fixed fiat set). Every spelling a vendor
// plausibly uses for the majors is covered; anything unrecognised is
// dropped rather than passed through as a garbled "currency" -- a wrong
// code would silently miscategorise the event under the wrong exposure
// filter, which is worse than omitting it entirely.
const COUNTRY_TO_CURRENCY: Readonly<Record<string, string>> = {
  US: "USD",
  USA: "USD",
  "UNITED STATES": "USD",
  EU: "EUR",
  EA: "EUR",
  EMU: "EUR",
  "EUROPEAN UNION": "EUR",
  "EURO AREA": "EUR",
  EUROZONE: "EUR",
  DE: "EUR",
  GERMANY: "EUR",
  FR: "EUR",
  FRANCE: "EUR",
  IT: "EUR",
  ITALY: "EUR",
  ES: "EUR",
  SPAIN: "EUR",
  GB: "GBP",
  UK: "GBP",
  "UNITED KINGDOM": "GBP",
  JP: "JPY",
  JAPAN: "JPY",
  CA: "CAD",
  CANADA: "CAD",
  AU: "AUD",
  AUSTRALIA: "AUD",
  NZ: "NZD",
  "NEW ZEALAND": "NZD",
  CH: "CHF",
  SWITZERLAND: "CHF",
  CN: "CNY",
  CHINA: "CNY",
};

/**
 * Economic-calendar adapter over Finnhub's `/calendar/economic` endpoint --
 * the calendar half docs/NEWS_FEED_PLAN.md's status note left unresolved
 * ("every candidate vendor needs an API key"). GdeltProvider stays keyless
 * for headlines; this is the keyed half, wired in only when NEWS_API_KEY is
 * set (src/news/providerFactory.ts) -- exactly the "future keyed adapter"
 * that key was already reserved for.
 *
 * IMPORTANT -- verification status: the endpoint path, query parameters
 * (from/to/token) and response field names (`economicCalendar[].event/
 * country/impact/actual/estimate/prev/time`) were cross-checked against
 * Finnhub's own published Go and Python client source (generated from
 * Finnhub's OpenAPI spec), not a live response in this session -- outbound
 * access to finnhub.io was unavailable in this container, the same
 * constraint gdeltProvider.ts's doc comment records for GDELT. The exact
 * representation of the `country` field (code vs. full name) could not be
 * confirmed at all; COUNTRY_TO_CURRENCY above is a best-effort mapping
 * covering both. `narrowCalendarEvent` drops anything that doesn't hold up,
 * so a wrong field name or an unmapped country degrades to that event being
 * skipped rather than a crash or a mis-filed currency -- but confirm this
 * adapter against a live response before relying on it in production.
 */
export class FinnhubCalendarProvider {
  constructor(
    private readonly apiKey: string,
    private readonly requestTimeoutMs: number
  ) {}

  async fetchCalendar(): Promise<CalendarEventPayload[]> {
    const now = Date.now();
    const url = new URL(FINNHUB_CALENDAR_URL);
    url.searchParams.set("from", isoDate(now - PAST_DAYS * DAY_MS));
    url.searchParams.set("to", isoDate(now + FUTURE_DAYS * DAY_MS));
    url.searchParams.set("token", this.apiKey);

    let response: Response;
    try {
      response = await fetch(url, { signal: AbortSignal.timeout(this.requestTimeoutMs) });
    } catch (error) {
      throw new NewsProviderError("Could not reach the Finnhub economic calendar API", error);
    }

    if (!response.ok) {
      const bodyText = await response.text().catch(() => "");
      throw new NewsProviderError(`Finnhub economic calendar API returned ${response.status}`, bodyText);
    }

    let body: unknown;
    try {
      body = await response.json();
    } catch (error) {
      throw new NewsProviderError("Finnhub economic calendar API returned a non-JSON response", error);
    }

    const rawEvents = extractEvents(body);
    if (rawEvents === null) {
      throw new NewsProviderError(
        "Finnhub economic calendar API response did not contain an economicCalendar array",
        body
      );
    }

    const events: CalendarEventPayload[] = [];
    for (const raw of rawEvents) {
      const event = narrowCalendarEvent(mapEvent(raw));
      if (event) events.push(event);
    }
    return events;
  }
}

function extractEvents(body: unknown): unknown[] | null {
  if (typeof body !== "object" || body === null || !("economicCalendar" in body)) return null;
  const events = (body as { economicCalendar: unknown }).economicCalendar;
  return Array.isArray(events) ? events : null;
}

/** Maps Finnhub's own field names onto narrowCalendarEvent's generic {at, currency, title, impact, actual?, forecast?, previous?} shape. */
function mapEvent(raw: unknown): unknown {
  if (typeof raw !== "object" || raw === null) return raw;
  const r = raw as Record<string, unknown>;
  return {
    at: parseFinnhubTime(r.time),
    currency: mapCountryToCurrency(r.country),
    title: r.event,
    impact: r.impact,
    actual: stringifyOrUndefined(r.actual),
    forecast: stringifyOrUndefined(r.estimate),
    previous: stringifyOrUndefined(r.prev),
  };
}

/** Finnhub's `time` is "YYYY-MM-DD HH:MM:SS" (UTC) -- reformat into an ISO string Date can parse. */
function parseFinnhubTime(raw: unknown): number {
  if (typeof raw !== "string") return NaN;
  const iso = raw.includes("T") ? raw : `${raw.replace(" ", "T")}Z`;
  const ms = Date.parse(iso);
  return Number.isFinite(ms) ? ms : NaN;
}

function mapCountryToCurrency(raw: unknown): string | undefined {
  if (typeof raw !== "string") return undefined;
  return COUNTRY_TO_CURRENCY[raw.trim().toUpperCase()];
}

function stringifyOrUndefined(value: unknown): string | undefined {
  if (typeof value === "string") return value;
  if (typeof value === "number" && Number.isFinite(value)) return String(value);
  return undefined;
}

function isoDate(ms: number): string {
  return new Date(ms).toISOString().slice(0, 10);
}
