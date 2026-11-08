import { describe, expect, it, vi } from "vitest";
import { runAssistantAgent } from "../src/assistant/agentLoop";
import { LlmProviderError, type ChatMessage, type ChatStepResult, type LlmProvider } from "../src/assistant/llmProvider";
import { createProposalSink, proposeSettingsChangeDefinition } from "../src/assistant/proposals";
import { ASSISTANT_TOOL_DEFINITIONS, type AssistantDataSource } from "../src/assistant/tools";

const data: AssistantDataSource = {
  accountInfo: () => undefined,
  positions: () => [{ symbol: "XAUUSD", direction: "BUY", volume: 0.1, openPrice: 2400, floatingPnl: -5 }],
  pendingOrders: () => [],
  regimeSnapshot: (symbol) => ({ symbol }) as never,
  structureSnapshot: (symbol) => ({ symbol }) as never,
  lastTick: () => undefined,
  tradeHistory: () => [],
  news: () => ({ fetchedAt: 0, stale: false, available: false, events: [], headlines: [] }),
  eaConfig: () => undefined,
  nowMs: () => 0,
};

function scripted(steps: ChatStepResult[]) {
  const calls: ChatMessage[][] = [];
  const step = vi.fn(async (_system: string, messages: ChatMessage[]) => {
    calls.push(structuredClone(messages));
    const next = steps.shift();
    if (!next) throw new Error("script exhausted");
    return next;
  });
  const provider: LlmProvider = { complete: vi.fn(), step };
  return { provider, step, calls };
}

const base = { system: "sys", question: "q", tools: ASSISTANT_TOOL_DEFINITIONS, data, maxToolRounds: 3, deadlineMs: 60_000 };

describe("runAssistantAgent", () => {
  it("returns a plain answer with no tools used when the model asks for none", async () => {
    const { provider, step } = scripted([{ text: "42", toolCalls: [] }]);
    await expect(runAssistantAgent({ ...base, provider })).resolves.toEqual({ answer: "42", toolsUsed: [] });
    expect(step).toHaveBeenCalledTimes(1);
  });

  it("executes a requested tool, feeds the result back, then returns the final answer", async () => {
    const { provider, calls } = scripted([
      { text: "", toolCalls: [{ id: "t1", name: "get_positions", input: {} }] },
      { text: "You hold 1 position.", toolCalls: [] },
    ]);
    const result = await runAssistantAgent({ ...base, provider });
    expect(result).toEqual({ answer: "You hold 1 position.", toolsUsed: ["get_positions"] });

    const second = calls[1];
    expect(second[1]).toMatchObject({ role: "assistant", toolCalls: [{ id: "t1", name: "get_positions" }] });
    expect(second[2]).toMatchObject({ role: "tool", results: [{ toolCallId: "t1", name: "get_positions" }] });
    expect(JSON.parse((second[2] as { results: { content: string }[] }).results[0].content).count).toBe(1);
  });

  it("replays history as alternating turns ahead of the new question", async () => {
    const { provider, calls } = scripted([{ text: "ok", toolCalls: [] }]);
    await runAssistantAgent({ ...base, provider, history: [{ question: "q1", answer: "a1" }], question: "why?" });
    expect(calls[0]).toEqual([
      { role: "user", content: "q1" },
      { role: "assistant", content: "a1" },
      { role: "user", content: "why?" },
    ]);
  });

  it("de-duplicates toolsUsed and ignores tool names the bridge doesn't define", async () => {
    const { provider } = scripted([
      { text: "", toolCalls: [{ id: "a", name: "get_positions", input: {} }, { id: "b", name: "close_everything", input: {} }] },
      { text: "", toolCalls: [{ id: "c", name: "get_positions", input: {} }] },
      { text: "done", toolCalls: [] },
    ]);
    const result = await runAssistantAgent({ ...base, provider });
    expect(result.toolsUsed).toEqual(["get_positions"]);
  });

  it("answers an unknown tool with an error result instead of failing the question", async () => {
    const { provider, calls } = scripted([
      { text: "", toolCalls: [{ id: "x", name: "close_everything", input: {} }] },
      { text: "I can't do that.", toolCalls: [] },
    ]);
    await runAssistantAgent({ ...base, provider });
    const tool = calls[1][2] as { results: { content: string }[] };
    expect(JSON.parse(tool.results[0].content).error).toMatch(/Unknown tool/);
  });

  it("forces an answer after maxToolRounds, ignoring further tool requests", async () => {
    const loop: ChatStepResult = { text: "", toolCalls: [{ id: "1", name: "get_positions", input: {} }] };
    const { provider, step, calls } = scripted([loop, loop, { text: "Best effort answer.", toolCalls: loop.toolCalls }]);
    const result = await runAssistantAgent({ ...base, provider, maxToolRounds: 2 });
    expect(result.answer).toBe("Best effort answer.");
    expect(step).toHaveBeenCalledTimes(3);
    const last = calls[2][calls[2].length - 1];
    expect(last).toMatchObject({ role: "user" });
    expect((last as { content: string }).content).toMatch(/Answer now/);
  });

  it("falls back to a fixed message when the forced round returns no text", async () => {
    const loop: ChatStepResult = { text: "", toolCalls: [{ id: "1", name: "get_positions", input: {} }] };
    const { provider } = scripted([loop, loop]);
    const result = await runAssistantAgent({ ...base, provider, maxToolRounds: 1 });
    expect(result.answer).toMatch(/couldn't finish/);
  });

  it("stops before another provider call once the deadline has passed", async () => {
    let clock = 0;
    const { provider, step } = scripted([{ text: "", toolCalls: [{ id: "1", name: "get_positions", input: {} }] }]);
    step.mockImplementationOnce(async () => {
      clock = 100_000;
      return { text: "", toolCalls: [{ id: "1", name: "get_positions", input: {} }] };
    });
    await expect(runAssistantAgent({ ...base, provider, nowMs: () => clock })).rejects.toThrow(LlmProviderError);
    expect(step).toHaveBeenCalledTimes(1);
  });

  it("propagates a provider error", async () => {
    const provider: LlmProvider = { complete: vi.fn(), step: vi.fn().mockRejectedValue(new LlmProviderError("down")) };
    await expect(runAssistantAgent({ ...base, provider })).rejects.toThrow("down");
  });

  describe("proposals", () => {
    const call = { id: "p1", name: "propose_settings_change", input: { command: "SET_EA_CONFIG", payload: { manualRiskGuard: { enabled: true, riskPercent: 1 } } } };

    it("collects a proposal into result.proposals", async () => {
      const { provider } = scripted([
        { text: "", toolCalls: [call] },
        { text: "Proposed.", toolCalls: [] },
      ]);
      const result = await runAssistantAgent({
        ...base,
        provider,
        tools: [...ASSISTANT_TOOL_DEFINITIONS, proposeSettingsChangeDefinition],
        proposalSink: createProposalSink(),
      });
      expect(result.proposals).toHaveLength(1);
      expect(result.proposals?.[0].command).toBe("SET_EA_CONFIG");
    });

    it("treats the tool as unknown without a sink", async () => {
      const { provider, calls } = scripted([
        { text: "", toolCalls: [call] },
        { text: "Sorry.", toolCalls: [] },
      ]);
      const result = await runAssistantAgent({ ...base, provider });
      expect(result.proposals).toBeUndefined();
      const content = (calls[1][2] as { results: { content: string }[] }).results[0].content;
      expect(JSON.parse(content).error).toMatch(/Unknown tool/);
    });

    it("keeps proposals made before the forced-final round", async () => {
      const { provider } = scripted([
        { text: "", toolCalls: [call] },
        { text: "done", toolCalls: [{ id: "x", name: "get_positions", input: {} }] },
      ]);
      const result = await runAssistantAgent({ ...base, maxToolRounds: 1, provider, proposalSink: createProposalSink() });
      expect(result.proposals).toHaveLength(1);
    });
  });
});
