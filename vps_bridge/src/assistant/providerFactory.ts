import { config } from "../config";
import { AnthropicProvider } from "./anthropicProvider";
import { LlmProvider } from "./llmProvider";
import { OpenAiCompatibleProvider } from "./openAiCompatibleProvider";

/**
 * Builds the configured provider once at startup, or `null` if the
 * assistant feature is unconfigured (missing API key, missing/invalid
 * provider, or missing model). `null` is the expected, non-error steady
 * state for an operator who hasn't opted in -- wsServer.ts checks for it and
 * replies ASSISTANT_UNAVAILABLE rather than the bridge failing to start.
 */
export function createAssistantProvider(): LlmProvider | null {
  const { provider, apiKey, model, baseUrl, requestTimeoutMs } = config.assistant;
  if (!provider || !apiKey || !model) return null;

  switch (provider) {
    case "anthropic":
      return new AnthropicProvider(apiKey, model, requestTimeoutMs);
    case "openai_compatible":
      return new OpenAiCompatibleProvider(apiKey, model, requestTimeoutMs, baseUrl);
  }
}
