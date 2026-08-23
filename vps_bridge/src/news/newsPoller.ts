import { createLogger } from "../logger";
import { config } from "../config";
import { NewsProvider } from "./newsProvider";
import { newsCache } from "./newsCache";

const logger = createLogger("newsPoller");

/**
 * The bridge's first true background data-refresh job. The only other
 * timers here are the WSS heartbeat, the TCP heartbeat, the listener-restart
 * backoff and the INIT handshake watchdog -- none of which fetches
 * anything from a third party. This one does, so it follows the same
 * lifecycle discipline as those: the interval lives on a field, `stop()`
 * clears it, and index.ts's shutdown path calls `stop()` so nothing leaks
 * on SIGINT/SIGTERM.
 *
 * One interval drives both the calendar and headlines fetch, at the
 * headlines cadence (config.news.refreshIntervalMs) -- a calendar changes
 * far less often, but fetching it on the same tick as headlines is one
 * timer to reason about and cancel instead of two, and an economic
 * calendar fetch is cheap enough that the extra cadence costs nothing. Each
 * of the two fetches is caught independently, so one source's outage never
 * blanks the other's most recent good reading.
 */
export class NewsPoller {
  private timer: ReturnType<typeof setInterval> | undefined;

  constructor(private readonly provider: NewsProvider) {}

  start(): void {
    if (this.timer) return;
    // Fires once immediately rather than waiting a full interval, so the
    // cache is warm by the time the app's first GET_NEWS can plausibly
    // arrive after bridge startup.
    void this.tick();
    this.timer = setInterval(() => void this.tick(), config.news.refreshIntervalMs);
  }

  stop(): void {
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = undefined;
    }
  }

  private async tick(): Promise<void> {
    // Catches its own errors -- an unhandled rejection inside a
    // setInterval callback takes the whole process down, and this process
    // holds a trader's live connection to their account (docs/
    // NEWS_FEED_PLAN.md's Open risks).
    const [events, headlines] = await Promise.all([
      this.provider.fetchCalendar().catch((error: unknown) => {
        logger.warn("News calendar refresh failed", { error: errorMessage(error) });
        return undefined;
      }),
      this.provider.fetchHeadlines().catch((error: unknown) => {
        logger.warn("News headlines refresh failed", { error: errorMessage(error) });
        return undefined;
      }),
    ]);

    if (events === undefined && headlines === undefined) {
      // Both failed: leave the previous snapshot exactly as it was --
      // it will simply read as more stale next time someone asks --
      // rather than overwriting it with nothing.
      return;
    }

    // One source failing keeps the OTHER side's previous reading rather
    // than blanking it: a calendar outage must not also hide headlines
    // that fetched fine this tick, and vice versa.
    const previous = newsCache.get();
    newsCache.set(events ?? previous.events, headlines ?? previous.headlines);
    logger.debug("News cache refreshed", { events: (events ?? previous.events).length, headlines: (headlines ?? previous.headlines).length });
  }
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}
