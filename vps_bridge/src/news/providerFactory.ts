import { config } from "../config";
import { GdeltProvider } from "./gdeltProvider";
import { NewsProvider } from "./newsProvider";

/**
 * Builds the configured news provider once at startup, or `null` if the
 * feature is unconfigured -- the expected, non-error steady state for an
 * operator who hasn't opted in. Mirrors
 * src/assistant/providerFactory.ts's createAssistantProvider exactly.
 *
 * Unlike the assistant, "gdelt" needs no API key (it is keyless by design
 * -- see gdeltProvider.ts), so NEWS_PROVIDER alone is enough to opt in;
 * NEWS_API_KEY stays available in config for a future keyed adapter without
 * every existing provider needing to read it.
 */
export function createNewsProvider(): NewsProvider | null {
  const { provider, requestTimeoutMs } = config.news;
  switch (provider) {
    case "gdelt":
      return new GdeltProvider(requestTimeoutMs);
    default:
      return null;
  }
}
