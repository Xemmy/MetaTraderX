import { fetchJson } from "../utils/fetchJson";
import { ChatMessage, ChatStepResult, LlmProvider, LlmProviderError, ToolCall, ToolDefinition } from "./llmProvider";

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
    const result = await this.step(system, [{ role: "user", content: userMessage }], []);
    if (result.text === "") {
      throw new LlmProviderError("Anthropic API response did not contain a text block");
    }
    return result.text;
  }

  async step(system: string, messages: ChatMessage[], tools: ToolDefinition[]): Promise<ChatStepResult> {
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
          messages: messages.map(toAnthropicMessage),
          // Omitted entirely (not `[]`) when there are none: the API rejects an empty tools array.
          ...(tools.length > 0
            ? {
                tools: tools.map((tool) => ({
                  name: tool.name,
                  description: tool.description,
                  input_schema: tool.inputSchema,
                })),
              }
            : {}),
        }),
      },
      this.requestTimeoutMs,
      { reachLabel: "the Anthropic API", label: "Anthropic API" },
      (message, cause) => new LlmProviderError(message, cause)
    );

    const result = parseContent(body);
    if (result === null || (result.text === "" && result.toolCalls.length === 0)) {
      throw new LlmProviderError("Anthropic API response did not contain a text block", body);
    }
    return result;
  }
}

/**
 * Maps the neutral history onto Messages API shapes. An assistant turn that
 * requested tools becomes text + `tool_use` blocks; the matching results go
 * back as a `user` turn of `tool_result` blocks, which is how the API
 * expects them.
 */
function toAnthropicMessage(message: ChatMessage): { role: "user" | "assistant"; content: unknown } {
  switch (message.role) {
    case "user":
      return { role: "user", content: message.content };
    case "assistant": {
      if (!message.toolCalls || message.toolCalls.length === 0) {
        return { role: "assistant", content: message.content };
      }
      const blocks: unknown[] = [];
      if (message.content !== "") blocks.push({ type: "text", text: message.content });
      for (const call of message.toolCalls) {
        blocks.push({ type: "tool_use", id: call.id, name: call.name, input: call.input });
      }
      return { role: "assistant", content: blocks };
    }
    case "tool":
      return {
        role: "user",
        content: message.results.map((result) => ({
          type: "tool_result",
          tool_use_id: result.toolCallId,
          content: result.content,
        })),
      };
  }
}

/**
 * Messages API replies with `content: [{type: "text", text: "..."} |
 * {type: "tool_use", id, name, input}, ...]`. Concatenates every text block
 * rather than assuming exactly one -- the API is free to split a long answer
 * across blocks -- and collects every tool_use block.
 */
function parseContent(body: unknown): ChatStepResult | null {
  if (typeof body !== "object" || body === null || !("content" in body)) return null;
  const content = (body as { content: unknown }).content;
  if (!Array.isArray(content)) return null;

  let text = "";
  const toolCalls: ToolCall[] = [];
  for (const block of content) {
    if (typeof block !== "object" || block === null) continue;
    const b = block as Record<string, unknown>;
    if (b.type === "text" && typeof b.text === "string") {
      text += b.text;
    } else if (b.type === "tool_use" && typeof b.id === "string" && typeof b.name === "string") {
      const input = typeof b.input === "object" && b.input !== null && !Array.isArray(b.input) ? b.input : {};
      toolCalls.push({ id: b.id, name: b.name, input: input as Record<string, unknown> });
    }
  }
  return { text, toolCalls };
}
