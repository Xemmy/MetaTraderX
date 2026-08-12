/**
 * The one capability every LLM adapter exposes to the assistant module: a
 * single-turn, non-streaming text completion. Deliberately narrow -- no
 * tool-use/function-calling surface exists here at all, on either adapter,
 * because the assistant is read-only by design (CLAUDE.md's "no destructive
 * assumptions" directive) and this interface is the enforcement point: a
 * capability that was never added here cannot later be wired to an action by
 * accident.
 */
export interface LlmProvider {
  /**
   * @param system The system prompt (promptBuilder.ts) -- read-only /
   *   no-hallucination instructions plus the redacted account context.
   * @param userMessage The trader's question, verbatim.
   * @returns The model's full answer text. Buffered: callers get one
   *   complete string, never partial chunks (Phase v1 decision -- streaming
   *   is a stated future upgrade, not built here).
   */
  complete(system: string, userMessage: string): Promise<string>;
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
