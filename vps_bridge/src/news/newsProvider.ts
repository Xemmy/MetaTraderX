import type { CalendarEventPayload, HeadlinePayload, NewsImpact } from "../schemas/types";

/**
 * The narrow interface every news adapter implements: fetch the raw
 * calendar and headlines. No trade-adjacent capability of any kind --
 * mirrors src/assistant/llmProvider.ts's reasoning, with more force here,
 * because this feature's entire safety claim is "it only displays"
 * (docs/NEWS_FEED_PLAN.md's "What 'purely informational' buys, and what it
 * costs"). A capability that was never added here cannot later be wired to
 * an action by accident.
 *
 * Two methods, not one, because docs/NEWS_FEED_PLAN.md commits to two
 * sources from the start (a calendar vendor and a headlines vendor) rather
 * than retrofitting the split later -- a single adapter class MAY serve
 * both from the same vendor (as GdeltProvider does, headlines only) or two
 * different vendors internally; the interface does not care which.
 */
export interface NewsProvider {
  fetchCalendar(): Promise<CalendarEventPayload[]>;
  fetchHeadlines(): Promise<HeadlinePayload[]>;
}

/**
 * Thrown by an adapter on any failure reaching or parsing the provider's
 * response (timeout, non-2xx, malformed body) -- mirrors LlmProviderError.
 * newsPoller.ts catches this, logs it, and leaves the previous cache in
 * place rather than emptying it: docs/NEWS_FEED_PLAN.md's "a failed
 * refresh simply leaves the previous cache in place, flagged stale."
 */
export class NewsProviderError extends Error {
  constructor(
    message: string,
    readonly cause?: unknown
  ) {
    super(message);
    this.name = "NewsProviderError";
  }
}

const VALID_IMPACTS: ReadonlySet<string> = new Set(["high", "medium", "low"]);

/**
 * Defensive narrowing shared by every adapter (and reapplied by
 * newsCache.ts as defense-in-depth): drops an entry rather than caching a
 * malformed one, exactly the stance narrowMtfStructure takes for
 * EA-originated payloads (wsServer.ts) -- a third-party vendor's response
 * deserves that treatment at least as much as the EA's own does. Returns
 * `undefined` for anything that doesn't hold up; callers filter those out.
 */
export function narrowCalendarEvent(raw: unknown): CalendarEventPayload | undefined {
  if (typeof raw !== "object" || raw === null) return undefined;
  const r = raw as Record<string, unknown>;
  if (typeof r.at !== "number" || !Number.isFinite(r.at)) return undefined;
  if (typeof r.currency !== "string" || r.currency.trim().length === 0) return undefined;
  if (typeof r.title !== "string" || r.title.trim().length === 0) return undefined;
  const impact = normalizeImpact(r.impact);
  if (!impact) return undefined;

  const event: CalendarEventPayload = {
    at: r.at,
    currency: r.currency.trim().toUpperCase().slice(0, 8),
    title: r.title.trim().slice(0, 200),
    impact,
  };
  if (typeof r.actual === "string") event.actual = r.actual.slice(0, 32);
  if (typeof r.forecast === "string") event.forecast = r.forecast.slice(0, 32);
  if (typeof r.previous === "string") event.previous = r.previous.slice(0, 32);
  return event;
}

/** Same stance as narrowCalendarEvent, for a headline entry. */
export function narrowHeadline(raw: unknown): HeadlinePayload | undefined {
  if (typeof raw !== "object" || raw === null) return undefined;
  const r = raw as Record<string, unknown>;
  if (typeof r.at !== "number" || !Number.isFinite(r.at)) return undefined;
  if (typeof r.source !== "string" || r.source.trim().length === 0) return undefined;
  if (typeof r.title !== "string" || r.title.trim().length === 0) return undefined;
  if (typeof r.url !== "string" || !isHttpUrl(r.url)) return undefined;

  return {
    at: r.at,
    source: r.source.trim().slice(0, 80),
    // Headlines are attacker-influenceable in principle (docs/
    // NEWS_FEED_PLAN.md's Open risks) -- length-bound and rendered as text,
    // never as markup, by the app.
    title: r.title.trim().slice(0, 300),
    url: r.url,
  };
}

function normalizeImpact(raw: unknown): NewsImpact | undefined {
  if (typeof raw === "string" && VALID_IMPACTS.has(raw.toLowerCase())) {
    return raw.toLowerCase() as NewsImpact;
  }
  // Some vendors rate impact 1-3 (or 0-3) instead of naming it.
  if (typeof raw === "number") {
    if (raw >= 3) return "high";
    if (raw === 2) return "medium";
    if (raw >= 0) return "low";
  }
  return undefined;
}

function isHttpUrl(value: string): boolean {
  try {
    const url = new URL(value);
    return url.protocol === "http:" || url.protocol === "https:";
  } catch {
    return false;
  }
}
