import { afterEach, describe, expect, it, vi } from "vitest";
import { AnthropicProvider } from "../src/assistant/anthropicProvider";
import { LlmProviderError } from "../src/assistant/llmProvider";

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}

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
