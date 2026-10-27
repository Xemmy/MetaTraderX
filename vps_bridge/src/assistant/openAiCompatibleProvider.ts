import { fetchJson } from "../utils/fetchJson";
import { ChatMessage, ChatStepResult, LlmProvider, LlmProviderError, ToolCall, ToolDefinition } from "./llmProvider";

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
    // A URL never legitimately contains whitespace, but a hand-edited .env
    // easily picks one up ("https://host/ v1beta/openai"), which fetch then
    // rejects as unreachable. Strip it rather than fail every question.
    const cleaned = baseUrl?.replace(/\s+/g, "");
    this.baseUrl = (cleaned || DEFAULT_BASE_URL).replace(/\/+$/, "");
  }

  async complete(system: string, userMessage: string): Promise<string> {
    const result = await this.step(system, [{ role: "user", content: userMessage }], []);
    if (result.text === "") {
      throw new LlmProviderError(`${this.baseUrl}'s response did not contain a message`);
    }
    return result.text;
  }

  async step(system: string, messages: ChatMessage[], tools: ToolDefinition[]): Promise<ChatStepResult> {
    const body = await fetchJson(
      `${this.baseUrl}/chat/completions`,
      {
        method: "POST",
        headers: {
          "content-type": "application/json",
          authorization: `Bearer ${this.apiKey}`,
        },
        body: JSON.stringify({
          model: this.model,
          messages: [{ role: "system", content: system }, ...messages.flatMap(toOpenAiMessages)],
          // Omitted entirely when there are none: several compatible gateways reject an empty `tools` array.
          ...(tools.length > 0
            ? {
                tools: tools.map((tool) => ({
                  type: "function",
                  function: { name: tool.name, description: tool.description, parameters: tool.inputSchema },
                })),
              }
            : {}),
        }),
      },
      this.requestTimeoutMs,
      { reachLabel: this.baseUrl, label: this.baseUrl },
      (message, cause) => new LlmProviderError(message, cause)
    );

    const result = parseMessage(body);
    if (result === null || (result.text === "" && result.toolCalls.length === 0)) {
      throw new LlmProviderError(`${this.baseUrl}'s response did not contain a message`, body);
    }
    return result;
  }
}

/**
 * Maps the neutral history onto Chat Completions messages. A `tool` turn
 * fans out to one `role: "tool"` message per result, which is how this
 * format wants them; `content` is `null` (not "") on an assistant turn that
 * only carries tool calls.
 */
function toOpenAiMessages(message: ChatMessage): unknown[] {
  switch (message.role) {
    case "user":
      return [{ role: "user", content: message.content }];
    case "assistant":
      if (!message.toolCalls || message.toolCalls.length === 0) {
        return [{ role: "assistant", content: message.content }];
      }
      return [
        {
          role: "assistant",
          content: message.content === "" ? null : message.content,
          tool_calls: message.toolCalls.map((call) => ({
            id: call.id,
            type: "function",
            function: { name: call.name, arguments: JSON.stringify(call.input) },
          })),
        },
      ];
    case "tool":
      return message.results.map((result) => ({
        role: "tool",
        tool_call_id: result.toolCallId,
        content: result.content,
      }));
  }
}

/**
 * Chat Completions replies with `choices: [{message: {content, tool_calls?}}, ...]`.
 * Only the first choice is read. `arguments` arrives as a JSON *string*; one
 * that doesn't parse becomes `{}` so the executor reports a clean "missing
 * argument" to the model instead of the whole question failing.
 */
function parseMessage(body: unknown): ChatStepResult | null {
  if (typeof body !== "object" || body === null || !("choices" in body)) return null;
  const choices = (body as { choices: unknown }).choices;
  if (!Array.isArray(choices) || choices.length === 0) return null;

  const first = choices[0];
  if (typeof first !== "object" || first === null || !("message" in first)) return null;
  const message = (first as { message: unknown }).message;
  if (typeof message !== "object" || message === null) return null;
  const { content, tool_calls: rawCalls } = message as { content?: unknown; tool_calls?: unknown };

  const toolCalls: ToolCall[] = [];
  if (Array.isArray(rawCalls)) {
    for (const raw of rawCalls) {
      if (typeof raw !== "object" || raw === null) continue;
      const call = raw as { id?: unknown; function?: { name?: unknown; arguments?: unknown } };
      if (typeof call.id !== "string" || typeof call.function?.name !== "string") continue;
      toolCalls.push({ id: call.id, name: call.function.name, input: parseArguments(call.function.arguments) });
    }
  }

  const text = typeof content === "string" ? content : "";
  if (text === "" && toolCalls.length === 0 && typeof content !== "string") return null;
  return { text, toolCalls };
}

function parseArguments(raw: unknown): Record<string, unknown> {
  if (typeof raw !== "string") return {};
  try {
    const parsed: unknown = JSON.parse(raw);
    return typeof parsed === "object" && parsed !== null && !Array.isArray(parsed) ? (parsed as Record<string, unknown>) : {};
  } catch {
    return {};
  }
}
