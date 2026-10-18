import { fetchJson } from "../utils/fetchJson";
import { LlmProvider, LlmProviderError } from "./llmProvider";

const ANTHROPIC_API_URL = "https://api.anthropic.com/v1/messages";
const ANTHROPIC_VERSION = "2023-06-01";

/**
 * Thin adapter over Anthropic's Messages API. No SDK dependency -- Node
 * 20+'s global `fetch` (package.json's `engines.node >= 20`) is enough for
 * one POST, same reasoning as openAiCompatibleProvider.ts.
 */
export class AnthropicProvider implements LlmProvider {
  constructor(
    private readonly apiKey: string,
    private readonly model: string,
    private readonly requestTimeoutMs: number
  ) {}

  async complete(system: string, userMessage: string): Promise<string> {
    const body = await fetchJson(
      ANTHROPIC_API_URL,
      {
        method: "POST",
        headers: {
          "content-type": "application/json",
          "x-api-key": this.apiKey,
          "anthropic-version": ANTHROPIC_VERSION,
        },
        body: JSON.stringify({
          model: this.model,
          max_tokens: 1024,
          system,
          messages: [{ role: "user", content: userMessage }],
        }),
      },
      this.requestTimeoutMs,
      { reachLabel: "the Anthropic API", label: "Anthropic API" },
      (message, cause) => new LlmProviderError(message, cause)
    );

    const text = extractText(body);
    if (text === null) {
      throw new LlmProviderError("Anthropic API response did not contain a text block", body);
    }
    return text;
  }
}

/**
 * Messages API replies with `content: [{type: "text", text: "..."}, ...]`.
 * Concatenates every text block rather than assuming exactly one -- the API
 * is free to split a long answer across blocks.
 */
function extractText(body: unknown): string | null {
  if (typeof body !== "object" || body === null || !("content" in body)) return null;
  const content = (body as { content: unknown }).content;
  if (!Array.isArray(content)) return null;

  const textParts = content
    .filter((block): block is { type: string; text: string } => {
      return (
        typeof block === "object" &&
        block !== null &&
        "type" in block &&
        (block as { type: unknown }).type === "text" &&
        typeof (block as { text: unknown }).text === "string"
      );
    })
    .map((block) => block.text);

  return textParts.length > 0 ? textParts.join("") : null;
}
