import type { AssistantContextPayload } from "../schemas/types";

/**
 * Turns a trader's question plus their redacted account context into the
 * system/user pair every LlmProvider.complete() call needs. Pure -- no
 * network, no provider-specific shape, so it's testable without a mocked
 * fetch and shared verbatim by both adapters.
 */
export function buildAssistantPrompt(
  question: string,
  context: AssistantContextPayload
): { system: string; userMessage: string } {
  return { system: buildSystemPrompt(context), userMessage: question };
}

/**
 * The read-only / no-hallucination contract lives here, not just in a
 * comment: it's stated to the model directly, since a prompt is the actual
 * enforcement point for "only use what you were given" (CLAUDE.md's
 * no-invented-data rule) and "never suggest this can place or manage a
 * trade" (CLAUDE.md's no-destructive-assumptions rule) -- there is no tool
 * access on the wire for the model to misuse (see llmProvider.ts), but a
 * model that doesn't know it's read-only might still answer as if it could
 * act, which is its own kind of misleading.
 */
function buildSystemPrompt(context: AssistantContextPayload): string {
  return [
    "You are a read-only assistant inside a MetaTrader 5 trading app. You answer questions " +
      "about the trader's account using ONLY the JSON account snapshot below -- never invent, " +
      "estimate, or assume a figure that isn't in it. If the snapshot doesn't contain what's " +
      "needed to answer, say so plainly instead of guessing.",
    "You cannot place, close, or modify any trade, and you have no ability to do so -- never " +
      "phrase an answer as if you could act on the trader's behalf. You may suggest what a " +
      "trader might consider, but the decision and the action are always theirs, made elsewhere " +
      "in the app.",
    "Keep answers short and concrete: lead with the number or fact being asked for, then at " +
      "most one or two sentences of context. This is read on a phone screen, not a report.",
    "Account snapshot (JSON):",
    JSON.stringify(context),
  ].join("\n\n");
}
