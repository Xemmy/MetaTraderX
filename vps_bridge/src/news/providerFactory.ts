import { config } from "../config";
import { GdeltProvider } from "./gdeltProvider";
import { FinnhubCalendarProvider } from "./finnhubCalendarProvider";
import { CalendarEventPayload, HeadlinePayload } from "../schemas/types";
import { NewsProvider } from "./newsProvider";

/**
 * Combines a headlines source with an optional calendar source into one
 * NewsProvider -- docs/NEWS_FEED_PLAN.md's "a single adapter class MAY
 * serve both... or two different vendors internally; the interface does
 * not care which", applied literally rather than by adding a second
 * concept to the interface. `calendar` is undefined when no calendar
 * vendor is configured, mirroring GdeltProvider's own
 * always-empty fetchCalendar() for that case.
 */
class CompositeNewsProvider implements NewsProvider {
  constructor(
    private readonly headlinesSource: Pick<NewsProvider, "fetchHeadlines">,
    private readonly calendarSource: Pick<NewsProvider, "fetchCalendar"> | undefined
  ) {}

  fetchCalendar(): Promise<CalendarEventPayload[]> {
    return this.calendarSource ? this.calendarSource.fetchCalendar() : Promise.resolve([]);
  }

  fetchHeadlines(): Promise<HeadlinePayload[]> {
    return this.headlinesSource.fetchHeadlines();
  }
}

interface NewsProviderConfig {
  provider: string | undefined;
  apiKey: string | undefined;
  requestTimeoutMs: number;
}

/**
 * The real selection logic, factored out of createNewsProvider() so it can
 * be exercised directly in tests without needing a different NEWS_PROVIDER/
 * NEWS_API_KEY in this process's actual environment (config.ts reads
 * process.env once at module load, same constraint
 * test/newsProviderFactory.test.ts's own doc comment already notes).
 */
export function buildNewsProvider(newsConfig: NewsProviderConfig): NewsProvider | null {
  switch (newsConfig.provider) {
    case "gdelt": {
      const headlines = new GdeltProvider(newsConfig.requestTimeoutMs);
      // NEWS_API_KEY is unused by GDELT itself (keyless by design) --
      // its presence is what opts the calendar half in, exactly the
      // "reserved for a future keyed adapter" this key already documented.
      const calendar = newsConfig.apiKey
        ? new FinnhubCalendarProvider(newsConfig.apiKey, newsConfig.requestTimeoutMs)
        : undefined;
      return new CompositeNewsProvider(headlines, calendar);
    }
    default:
      return null;
  }
}

/**
 * Builds the configured news provider once at startup, or `null` if the
 * feature is unconfigured -- the expected, non-error steady state for an
 * operator who hasn't opted in. Mirrors
 * src/assistant/providerFactory.ts's createAssistantProvider exactly.
 */
export function createNewsProvider(): NewsProvider | null {
  return buildNewsProvider(config.news);
}
