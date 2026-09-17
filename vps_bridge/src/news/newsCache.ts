import { config } from "../config";
import type { CalendarEventPayload, HeadlinePayload, NewsFeedPayload } from "../schemas/types";
import { narrowCalendarEvent, narrowHeadline } from "./newsProvider";

interface NewsSnapshot {
  fetchedAt: number;
  events: CalendarEventPayload[];
  headlines: HeadlinePayload[];
}

// Headlines-only: GDELT's DOC API caps a single response at MAX_RECORDS
// (gdeltProvider.ts), sorted newest-first, so any one poll only ever sees
// the most recent slice of a busy query -- older headlines fall off the
// vendor's own response long before they're actually stale. Accumulating
// across polls (dedup by url, prune anything past HEADLINE_RETENTION_MS) is
// what gives the trader a real month of coverage instead of whatever fit in
// the latest 15-minute snapshot. Calendar events deliberately do NOT get
// this treatment: FinnhubCalendarProvider requests an explicit from/to date
// range covering the full window on every single call, so each poll's
// `events` already IS the whole window -- accumulating it would just be
// re-merging the same range with itself, and would leave stale entries
// (a cancelled event, say) sitting in the cache forever with nothing to
// prune them.
const HEADLINE_RETENTION_MS = 30 * 24 * 60 * 60 * 1000;
// Bounds memory on a long-running process. Generous relative to a 15-minute
// poll cadence over 30 days (2,880 polls): reaching this cap needs well
// under one distinct new headline per poll, on average.
const MAX_STORED_HEADLINES = 500;

/**
 * Process-wide news cache -- the first non-account-keyed cache in this
 * bridge. Every existing cache lives in `Map<accountId, T>` on
 * WsRelayServer (or, for symbolCatalog, is account-keyed internally); news
 * is identical for every account, so this is a single module-level
 * singleton instead, mirroring symbolCatalog's shape
 * (utils/symbolMapper.ts).
 *
 * Staleness is a flag, not an eviction (config.ts's stance for
 * regimeStaleAfterMs, reused here): a reading older than
 * config.news.staleAfterMs is still returned, flagged `stale`, rather than
 * dropped. A failed refresh (newsPoller.ts) simply never calls `set()`
 * again, so the previous snapshot -- and its now-stale flag -- is what
 * GET_NEWS answers with. `undefined` (nothing has ever landed) is the only
 * state that answers `available: false`.
 */
class NewsCache {
  private snapshot: NewsSnapshot | undefined;

  /**
   * Re-narrows every entry before storing, as defense-in-depth on top of
   * whatever narrowing the adapter itself already did -- the same "never
   * let unvalidated third-party strings reach the wire" stance
   * narrowMtfStructure takes for EA payloads (wsServer.ts), applied here to
   * a news vendor's response. Headlines are then merged into whatever was
   * already cached (deduped by url, this call's copy winning on a
   * collision) rather than replacing it outright -- see
   * HEADLINE_RETENTION_MS's comment for why.
   */
  set(events: CalendarEventPayload[], headlines: HeadlinePayload[]): void {
    const now = Date.now();
    const narrowedHeadlines = headlines.map(narrowHeadline).filter((h): h is HeadlinePayload => h !== undefined);

    const merged = new Map<string, HeadlinePayload>();
    for (const h of this.snapshot?.headlines ?? []) merged.set(h.url, h);
    for (const h of narrowedHeadlines) merged.set(h.url, h);

    const retainedHeadlines = [...merged.values()]
      .filter((h) => now - h.at <= HEADLINE_RETENTION_MS)
      .sort((a, b) => b.at - a.at)
      .slice(0, MAX_STORED_HEADLINES);

    this.snapshot = {
      fetchedAt: now,
      events: events.map(narrowCalendarEvent).filter((e): e is CalendarEventPayload => e !== undefined),
      headlines: retainedHeadlines,
    };
  }

  get(): NewsFeedPayload {
    if (!this.snapshot) {
      return { fetchedAt: 0, stale: false, available: false, events: [], headlines: [] };
    }
    const stale = Date.now() - this.snapshot.fetchedAt > config.news.staleAfterMs;
    return {
      fetchedAt: this.snapshot.fetchedAt,
      stale,
      available: true,
      events: this.snapshot.events,
      headlines: this.snapshot.headlines,
    };
  }

  /** Test-only: resets to the never-fetched state. */
  clear(): void {
    this.snapshot = undefined;
  }
}

export const newsCache = new NewsCache();
