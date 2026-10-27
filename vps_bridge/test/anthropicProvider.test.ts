import { afterEach, describe, expect, it, vi } from "vitest";
import { AnthropicProvider } from "../src/assistant/anthropicProvider";
import { LlmProviderError } from "../src/assistant/llmProvider";
import { jsonResponse } from "./helpers/jsonResponse";

describe("AnthropicProvider", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("posts to the Messages API with the model, system prompt and user message", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { content: [{ type: "text", text: "42" }] }));
    vi.stubGlobal("fetch", fetchMock);

    const provider = new AnthropicProvider("test-key", "claude-sonnet-5", 20_000);
    await provider.complete("You are a test.", "What is the answer?");

    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe("https://api.anthropic.com/v1/messages");
    expect(init.headers["x-api-key"]).toBe("test-key");
    expect(init.headers["anthropic-version"]).toBeTruthy();
    const body = JSON.parse(init.body);
    expect(body.model).toBe("claude-sonnet-5");
    expect(body.system).toBe("You are a test.");
    expect(body.messages).toEqual([{ role: "user", content: "What is the answer?" }]);
  });

  it("returns the concatenated text of every text content block", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse(200, {
          content: [
            { type: "text", text: "Part one. " },
            { type: "text", text: "Part two." },
          ],
        })
      )
    );

    const provider = new AnthropicProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).resolves.toBe("Part one. Part two.");
  });

  it("throws LlmProviderError on a non-2xx response", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(401, { error: "invalid api key" })));

    const provider = new AnthropicProvider("bad-key", "m", 20_000);
    await expect(provider.complete("s", "u")).rejects.toThrow(LlmProviderError);
  });

  it("throws LlmProviderError when fetch itself rejects (network failure, timeout)", async () => {
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new Error("timed out")));

    const provider = new AnthropicProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).rejects.toThrow(LlmProviderError);
  });

  it("throws LlmProviderError when the response has no text content block", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(200, { content: [] })));

    const provider = new AnthropicProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).rejects.toThrow(LlmProviderError);
  });

  it("throws LlmProviderError on a non-JSON response body", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response("not json", { status: 200 })));

    const provider = new AnthropicProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).rejects.toThrow(LlmProviderError);
  });
});

describe("AnthropicProvider.step (tool use)", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  const tools = [{ name: "get_positions", description: "d", inputSchema: { type: "object", properties: {} } }];

  it("sends tools as input_schema definitions, and omits the key when there are none", async () => {
    const fetchMock = vi.fn().mockImplementation(async () => jsonResponse(200, { content: [{ type: "text", text: "ok" }] }));
    vi.stubGlobal("fetch", fetchMock);
    const provider = new AnthropicProvider("k", "m", 20_000);

    await provider.step("s", [{ role: "user", content: "q" }], tools);
    expect(JSON.parse(fetchMock.mock.calls[0][1].body).tools).toEqual([
      { name: "get_positions", description: "d", input_schema: { type: "object", properties: {} } },
    ]);

    await provider.step("s", [{ role: "user", content: "q" }], []);
    expect(JSON.parse(fetchMock.mock.calls[1][1].body)).not.toHaveProperty("tools");
  });

  it("parses tool_use blocks alongside text", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse(200, {
          content: [
            { type: "text", text: "Checking." },
            { type: "tool_use", id: "tu_1", name: "get_positions", input: { a: 1 } },
          ],
        })
      )
    );
    const result = await new AnthropicProvider("k", "m", 20_000).step("s", [{ role: "user", content: "q" }], tools);
    expect(result).toEqual({ text: "Checking.", toolCalls: [{ id: "tu_1", name: "get_positions", input: { a: 1 } }] });
  });

  it("maps assistant tool calls and tool results onto tool_use / tool_result blocks", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { content: [{ type: "text", text: "ok" }] }));
    vi.stubGlobal("fetch", fetchMock);
    await new AnthropicProvider("k", "m", 20_000).step(
      "s",
      [
        { role: "user", content: "q" },
        { role: "assistant", content: "", toolCalls: [{ id: "tu_1", name: "get_positions", input: {} }] },
        { role: "tool", results: [{ toolCallId: "tu_1", name: "get_positions", content: '{"count":0}' }] },
      ],
      tools
    );
    expect(JSON.parse(fetchMock.mock.calls[0][1].body).messages).toEqual([
      { role: "user", content: "q" },
      { role: "assistant", content: [{ type: "tool_use", id: "tu_1", name: "get_positions", input: {} }] },
      { role: "user", content: [{ type: "tool_result", tool_use_id: "tu_1", content: '{"count":0}' }] },
    ]);
  });

  it("accepts a tool-only reply with no text, but rejects an empty one", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(200, { content: [{ type: "tool_use", id: "i", name: "n", input: {} }] })));
    await expect(new AnthropicProvider("k", "m", 1).step("s", [{ role: "user", content: "q" }], tools)).resolves.toMatchObject({ text: "" });

    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(200, { content: [] })));
    await expect(new AnthropicProvider("k", "m", 1).step("s", [{ role: "user", content: "q" }], tools)).rejects.toThrow(LlmProviderError);
  });
});
