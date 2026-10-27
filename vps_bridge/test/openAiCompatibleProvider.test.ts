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
