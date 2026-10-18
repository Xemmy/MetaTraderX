/**
 * The fetch -> check status -> parse JSON sequence every outbound HTTP
 * adapter (assistant/*Provider.ts, news/*Provider.ts) runs, with each
 * failure turned into the adapter's own error type so callers keep catching
 * exactly what they did before.
 *
 * Messages are built from two labels because the adapters word them
 * differently: "Could not reach `<reachLabel>`" (e.g. "the Anthropic API"),
 * then "`<label>` returned 503" / "`<label>` returned a non-JSON response"
 * (e.g. "Anthropic API").
 */
export interface FetchJsonLabels {
  /** Completes "Could not reach ..." when the request itself fails (network, timeout). */
  reachLabel: string;
  /** Subject of "... returned <status>" and "... returned a non-JSON response". */
  label: string;
}

export async function fetchJson(
  url: string | URL,
  init: RequestInit,
  timeoutMs: number,
  labels: FetchJsonLabels,
  makeError: (message: string, cause: unknown) => Error
): Promise<unknown> {
  let response: Response;
  try {
    response = await fetch(url, { ...init, signal: AbortSignal.timeout(timeoutMs) });
  } catch (error) {
    throw makeError(`Could not reach ${labels.reachLabel}`, error);
  }

  if (!response.ok) {
    const bodyText = await response.text().catch(() => "");
    throw makeError(`${labels.label} returned ${response.status}`, bodyText);
  }

  try {
    return await response.json();
  } catch (error) {
    throw makeError(`${labels.label} returned a non-JSON response`, error);
  }
}
