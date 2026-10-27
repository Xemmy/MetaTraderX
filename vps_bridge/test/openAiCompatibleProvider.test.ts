import { afterEach, describe, expect, it, vi } from "vitest";
import { OpenAiCompatibleProvider } from "../src/assistant/openAiCompatibleProvider";
import { LlmProviderError } from "../src/assistant/llmProvider";
import { jsonResponse } from "./helpers/jsonResponse";

describe("OpenAiCompatibleProvider", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("defaults to OpenAI's own API when no baseUrl is given", async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValue(jsonResponse(200, { choices: [{ message: { content: "42" } }] }));
    vi.stubGlobal("fetch", fetchMock);

    const provider = new OpenAiCompatibleProvider("test-key", "gpt-4o-mini", 20_000);
    await provider.complete("You are a test.", "What is the answer?");

    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe("https://api.openai.com/v1/chat/completions");
    expect(init.headers.authorization).toBe("Bearer test-key");
    const body = JSON.parse(init.body);
    expect(body.model).toBe("gpt-4o-mini");
    expect(body.messages).toEqual([
      { role: "system", content: "You are a test." },
      { role: "user", content: "What is the answer?" },
    ]);
  });

  it("targets a custom baseUrl for a compatible endpoint (Groq/Together/self-hosted)", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { choices: [{ message: { content: "ok" } }] }));
    vi.stubGlobal("fetch", fetchMock);

    const provider = new OpenAiCompatibleProvider("k", "llama-3", 20_000, "https://api.groq.com/openai/v1");
    await provider.complete("s", "u");

    expect(fetchMock.mock.calls[0][0]).toBe("https://api.groq.com/openai/v1/chat/completions");
  });

  it("strips a trailing slash from a configured baseUrl", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { choices: [{ message: { content: "ok" } }] }));
    vi.stubGlobal("fetch", fetchMock);

    const provider = new OpenAiCompatibleProvider("k", "m", 20_000, "https://example.com/v1/");
    await provider.complete("s", "u");

    expect(fetchMock.mock.calls[0][0]).toBe("https://example.com/v1/chat/completions");
  });

  it("strips stray whitespace from a hand-edited baseUrl", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { choices: [{ message: { content: "ok" } }] }));
    vi.stubGlobal("fetch", fetchMock);

    const provider = new OpenAiCompatibleProvider(
      "k",
      "m",
      20_000,
      " https://generativelanguage.googleapis.com/ v1beta/openai "
    );
    await provider.complete("s", "u");

    expect(fetchMock.mock.calls[0][0]).toBe(
      "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
    );
  });

  it("returns the first choice's message content", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse(200, {
          choices: [{ message: { content: "First." } }, { message: { content: "Second (ignored)." } }],
        })
      )
    );

    const provider = new OpenAiCompatibleProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).resolves.toBe("First.");
  });

  it("throws LlmProviderError on a non-2xx response", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(429, { error: "rate limited" })));

    const provider = new OpenAiCompatibleProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).rejects.toThrow(LlmProviderError);
  });

  it("throws LlmProviderError when fetch itself rejects", async () => {
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new Error("network down")));

    const provider = new OpenAiCompatibleProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).rejects.toThrow(LlmProviderError);
  });

  it("throws LlmProviderError when choices is empty", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(jsonResponse(200, { choices: [] })));

    const provider = new OpenAiCompatibleProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).rejects.toThrow(LlmProviderError);
  });

  it("throws LlmProviderError on a non-JSON response body", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response("not json", { status: 200 })));

    const provider = new OpenAiCompatibleProvider("k", "m", 20_000);
    await expect(provider.complete("s", "u")).rejects.toThrow(LlmProviderError);
  });
});

describe("OpenAiCompatibleProvider.step (tool use)", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  const tools = [{ name: "get_positions", description: "d", inputSchema: { type: "object", properties: {} } }];

  it("sends tools as function definitions, and omits the key when there are none", async () => {
    const fetchMock = vi.fn().mockImplementation(async () => jsonResponse(200, { choices: [{ message: { content: "ok" } }] }));
    vi.stubGlobal("fetch", fetchMock);
    const provider = new OpenAiCompatibleProvider("k", "m", 20_000);

    await provider.step("s", [{ role: "user", content: "q" }], tools);
    expect(JSON.parse(fetchMock.mock.calls[0][1].body).tools).toEqual([
      { type: "function", function: { name: "get_positions", description: "d", parameters: { type: "object", properties: {} } } },
    ]);

    await provider.step("s", [{ role: "user", content: "q" }], []);
    expect(JSON.parse(fetchMock.mock.calls[1][1].body)).not.toHaveProperty("tools");
  });

  it("parses tool_calls, decoding the JSON-string arguments", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        jsonResponse(200, {
          choices: [
            {
              message: {
                content: null,
                tool_calls: [
                  { id: "c1", type: "function", function: { name: "get_structure", arguments: '{"symbol":"XAUUSD"}' } },
                  { id: "c2", type: "function", function: { name: "get_positions", arguments: "not json" } },
                ],
              },
            },
          ],
        })
      )
    );
    const result = await new OpenAiCompatibleProvider("k", "m", 20_000).step("s", [{ role: "user", content: "q" }], tools);
    expect(result).toEqual({
      text: "",
      toolCalls: [
        { id: "c1", name: "get_structure", input: { symbol: "XAUUSD" } },
        { id: "c2", name: "get_positions", input: {} },
      ],
    });
  });

  it("maps assistant tool calls and results onto tool_calls / role:tool messages", async () => {
    const fetchMock = vi.fn().mockResolvedValue(jsonResponse(200, { choices: [{ message: { content: "ok" } }] }));
    vi.stubGlobal("fetch", fetchMock);
    await new OpenAiCompatibleProvider("k", "m", 20_000).step(
      "sys",
      [
        { role: "user", content: "q" },
        { role: "assistant", content: "", toolCalls: [{ id: "c1", name: "get_positions", input: {} }] },
        { role: "tool", results: [{ toolCallId: "c1", name: "get_positions", content: "{}" }] },
      ],
      tools
    );
    expect(JSON.parse(fetchMock.mock.calls[0][1].body).messages).toEqual([
      { role: "system", content: "sys" },
      { role: "user", content: "q" },
      {
        role: "assistant",
        content: null,
        tool_calls: [{ id: "c1", type: "function", function: { name: "get_positions", arguments: "{}" } }],
      },
      { role: "tool", tool_call_id: "c1", content: "{}" },
    ]);
  });
});
