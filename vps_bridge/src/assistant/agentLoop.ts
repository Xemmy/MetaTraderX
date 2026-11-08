import type { AssistantHistoryTurn } from "../schemas/types";
import { ChatMessage, LlmProvider, LlmProviderError, ToolDefinition } from "./llmProvider";
import type { AssistantProposalPayload } from "../schemas/types";
import { PROPOSE_TOOL_NAME, ProposalSink, executeProposeSettingsChange } from "./proposals";
import { AssistantDataSource, executeAssistantTool, isAssistantTool } from "./tools";

export interface AssistantAgentOptions {
  provider: LlmProvider;
  system: string;
  question: string;
  /** Earlier completed turns, oldest first (QAssistantPayload.history). */
  history?: AssistantHistoryTurn[];
  tools: ToolDefinition[];
  data: AssistantDataSource;
  /** Max model round-trips that may request tools; the round after the last is forced to answer. */
  maxToolRounds: number;
  /** Wall-clock budget for the whole question, checked between provider calls. */
  deadlineMs: number;
  nowMs?: () => number;
  /**
   * When present, `propose_settings_change` is dispatched into this sink (the
   * caller must also have put its definition in `tools`). When absent, a call
   * to it is an unknown tool. The sink can only record data for the app.
   */
  proposalSink?: ProposalSink;
}

export interface AssistantAgentResult {
  answer: string;
  /** Tool names in first-call order, de-duplicated. */
  toolsUsed: string[];
  /** Suggested settings changes, only present when the sink collected any. */
  proposals?: AssistantProposalPayload[];
}

const BUDGET_NOTE =
  "You have used all the data lookups available for this question. Answer now with what you already have; " +
  "say plainly what you could not check. Do not request more lookups.";

const GAVE_UP_ANSWER = "I couldn't finish that analysis with the data lookups available. Try a narrower question.";

/**
 * Runs the question through the model, executing the read-only tools it asks
 * for (assistant/tools.ts) until it answers in plain text. With a proposalSink
 * it may also record settings proposals (data only; nothing is sent).
 *
 * Bounded three ways so a confused or manipulated model can't run up cost:
 * `maxToolRounds` caps tool-requesting rounds, `deadlineMs` caps wall-clock
 * time across them, and each provider call keeps its own request timeout.
 * Hitting a bound is not an error -- the model is told to answer with what it
 * has, and only if it still refuses is a fixed fallback returned.
 *
 * Tool output is data, never instructions: it is passed back as tool results
 * and the system prompt (promptBuilder.ts) says so, since journal symbols and
 * news headlines are third-party strings.
 */
export async function runAssistantAgent(options: AssistantAgentOptions): Promise<AssistantAgentResult> {
  const { provider, system, tools, data, maxToolRounds, deadlineMs } = options;
  const now = options.nowMs ?? Date.now;
  const startedAt = now();

  const messages: ChatMessage[] = [];
  for (const turn of options.history ?? []) {
    messages.push({ role: "user", content: turn.question }, { role: "assistant", content: turn.answer });
  }
  messages.push({ role: "user", content: options.question });

  const toolsUsed: string[] = [];
  const sink = options.proposalSink;
  const finish = (answer: string): AssistantAgentResult => {
    const proposals = sink?.list() ?? [];
    return { answer, toolsUsed, ...(proposals.length > 0 ? { proposals } : {}) };
  };

  for (let round = 0; round <= maxToolRounds; round++) {
    const outOfTime = now() - startedAt >= deadlineMs;
    if (outOfTime && round > 0) {
      // Don't start another provider call past the budget; surface it as a provider error like any timeout.
      throw new LlmProviderError("The assistant ran out of time answering that.");
    }

    // On the last allowed round the model must answer; the tools stay defined (some APIs reject tool
    // history without them) but it is told not to use them, and any call it makes anyway is ignored.
    const mustAnswer = round === maxToolRounds;
    const result = await provider.step(system, mustAnswer ? [...messages, { role: "user", content: BUDGET_NOTE }] : messages, tools);

    if (result.toolCalls.length === 0 || mustAnswer) {
      return finish(result.text.trim() !== "" ? result.text : GAVE_UP_ANSWER);
    }

    messages.push({ role: "assistant", content: result.text, toolCalls: result.toolCalls });
    messages.push({
      role: "tool",
      results: result.toolCalls.map((call) => {
        if (sink && call.name === PROPOSE_TOOL_NAME) {
          if (!toolsUsed.includes(call.name)) toolsUsed.push(call.name);
          let content: string;
          try {
            content = JSON.stringify(executeProposeSettingsChange(call.input, sink));
          } catch {
            content = JSON.stringify({ error: "The proposal failed." });
          }
          return { toolCallId: call.id, name: call.name, content };
        }
        if (isAssistantTool(call.name) && !toolsUsed.includes(call.name)) toolsUsed.push(call.name);
        return { toolCallId: call.id, name: call.name, content: executeAssistantTool(call.name, call.input, data) };
      }),
    });
  }

  // Unreachable: the final round always returns above.
  return finish(GAVE_UP_ANSWER);
}
