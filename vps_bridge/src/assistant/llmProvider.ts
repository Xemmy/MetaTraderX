/**
 * A data lookup (or, with the app's opt-in, the propose_settings_change
 * tool, which only records a proposal for the app) the model may request
 * mid-answer. Defined by the
 * bridge (assistant/tools.ts), never by the client or the model: this
 * interface only describes the shape adapters translate into each provider's
 * tool format. `inputSchema` is JSON Schema for the arguments.
 */
export interface ToolDefinition {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
}

/** A tool invocation the model asked for. `input` is untrusted model output -- executors must validate it. */
export interface ToolCall {
  id: string;
  name: string;
  input: Record<string, unknown>;
}

/** The result of one executed [ToolCall], fed back to the model as text. */
export interface ToolResult {
  toolCallId: string;
  name: string;
  content: string;
}

/**
 * Provider-neutral conversation history. Each adapter maps it onto its own
 * wire format (Anthropic content blocks / Chat Completions tool messages), so
 * the agent loop (agentLoop.ts) is written once.
 */
export type ChatMessage =
  | { role: "user"; content: string }
  | { role: "assistant"; content: string; toolCalls?: ToolCall[] }
  | { role: "tool"; results: ToolResult[] };

/** One model turn: some text, some tool requests, or both. No tool calls means the answer is final. */
export interface ChatStepResult {
  text: string;
  toolCalls: ToolCall[];
}

/**
 * The capabilities every LLM adapter exposes to the assistant module.
 * Non-streaming: callers get one complete result, never partial chunks
 * (streaming is a stated future upgrade, not built here).
 *
 * Tool use is supported, but the tools themselves are the enforcement point
 * for CLAUDE.md's "no destructive assumptions" directive: the only tools that
 * can ever be offered are the read-only ones assistant/tools.ts defines, and
 * they only read caches the bridge already holds. An adapter has no way to
 * register or execute a tool of its own, so nothing here can reach a trade
 * path.
 */
export interface LlmProvider {
  /**
   * Single-turn, tool-less completion.
   *
   * @param system The system prompt (promptBuilder.ts).
   * @param userMessage The trader's question, verbatim.
   * @returns The model's full answer text.
   */
  complete(system: string, userMessage: string): Promise<string>;

  /**
   * One round of a (possibly tool-using) conversation. The caller executes
   * any returned `toolCalls`, appends the assistant message and a `tool`
   * message to `messages`, and calls again -- see agentLoop.ts.
   *
   * @param tools Offered to the model; pass `[]` for a plain completion.
   */
  step(system: string, messages: ChatMessage[], tools: ToolDefinition[]): Promise<ChatStepResult>;
}

/**
 * Thrown by an adapter on any failure reaching or parsing the provider's
 * response (timeout, non-2xx, malformed body). wsServer.ts catches this and
 * replies with the trader-readable ASSISTANT_PROVIDER_ERROR code rather than
 * letting a raw fetch/provider error string reach the wire.
 */
export class LlmProviderError extends Error {
  constructor(
    message: string,
    readonly cause?: unknown
  ) {
    super(message);
    this.name = "LlmProviderError";
  }
}
