import { config } from "../config";
import type { CalendarEventPayload, HeadlinePayload, NewsFeedPayload } from "../schemas/types";
import { narrowCalendarEvent, narrowHeadline } from "./newsProvider";

interface NewsSnapshot {
  fetchedAt: number;
  events: CalendarEventPayload[];
  headlines: HeadlinePayload[];
}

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
   * a news vendor's response.
   */
  set(events: CalendarEventPayload[], headlines: HeadlinePayload[]): void {
    this.snapshot = {
      fetchedAt: Date.now(),
      events: events.map(narrowCalendarEvent).filter((e): e is CalendarEventPayload => e !== undefined),
      headlines: headlines.map(narrowHeadline).filter((h): h is HeadlinePayload => h !== undefined),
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
