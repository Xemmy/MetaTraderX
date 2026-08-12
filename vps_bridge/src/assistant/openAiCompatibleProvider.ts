import { LlmProvider, LlmProviderError } from "./llmProvider";

const DEFAULT_BASE_URL = "https://api.openai.com/v1";

/**
 * Thin adapter over any Chat Completions-shaped endpoint: OpenAI itself
 * (default baseUrl), or a compatible one (Groq, Together, a self-hosted
 * gateway) via `baseUrl`. One shape covers all of them because they all
 * mirror OpenAI's `/chat/completions` request/response schema by design --
 * that compatibility is the entire point of "OpenAI-compatible" as a
 * category. No SDK dependency; Node 20+'s global `fetch`
 * (package.json's `engines.node >= 20`) is enough for one POST.
 */
export class OpenAiCompatibleProvider implements LlmProvider {
  private readonly baseUrl: string;

  constructor(
    private readonly apiKey: string,
    private readonly model: string,
    private readonly requestTimeoutMs: number,
    baseUrl?: string
  ) {
    this.baseUrl = (baseUrl ?? DEFAULT_BASE_URL).replace(/\/+$/, "");
  }

  async complete(system: string, userMessage: string): Promise<string> {
    let response: Response;
    try {
      response = await fetch(`${this.baseUrl}/chat/completions`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          authorization: `Bearer ${this.apiKey}`,
        },
        body: JSON.stringify({
          model: this.model,
          messages: [
            { role: "system", content: system },
            { role: "user", content: userMessage },
          ],
        }),
        signal: AbortSignal.timeout(this.requestTimeoutMs),
      });
    } catch (error) {
      throw new LlmProviderError(`Could not reach ${this.baseUrl}`, error);
    }

    if (!response.ok) {
      const bodyText = await response.text().catch(() => "");
      throw new LlmProviderError(`${this.baseUrl} returned ${response.status}`, bodyText);
    }

    let body: unknown;
    try {
      body = await response.json();
    } catch (error) {
      throw new LlmProviderError(`${this.baseUrl} returned a non-JSON response`, error);
    }

    const text = extractText(body);
    if (text === null) {
      throw new LlmProviderError(`${this.baseUrl}'s response did not contain a message`, body);
    }
    return text;
  }
}

/** Chat Completions replies with `choices: [{message: {content: "..."}}, ...]`. */
function extractText(body: unknown): string | null {
  if (typeof body !== "object" || body === null || !("choices" in body)) return null;
  const choices = (body as { choices: unknown }).choices;
  if (!Array.isArray(choices) || choices.length === 0) return null;

  const first = choices[0];
  if (typeof first !== "object" || first === null || !("message" in first)) return null;
  const message = (first as { message: unknown }).message;
  if (typeof message !== "object" || message === null || !("content" in message)) return null;
  const content = (message as { content: unknown }).content;

  return typeof content === "string" ? content : null;
}
