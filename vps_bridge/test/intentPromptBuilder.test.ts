import { describe, expect, it } from "vitest";
import { buildTradeTextPrompt } from "../src/tradeText/intentPromptBuilder";
import type { ParseTradeTextPayload } from "../src/schemas/types";

const context: ParseTradeTextPayload["context"] = {
  balance: 10_000,
  currency: "USD",
  availableSymbols: ["XAUUSD", "EURUSD", "AUDUSD", "USDJPY"],
};

describe("buildTradeTextPrompt", () => {
  it("passes the sentence through to userMessage verbatim", () => {
    const { userMessage } = buildTradeTextPrompt("sell gold eurusd audusd and buy usdjpy, risk 2% per trade", context);
    expect(userMessage).toBe("sell gold eurusd audusd and buy usdjpy, risk 2% per trade");
  });

  it("embeds the context as JSON in the system prompt", () => {
    const { system } = buildTradeTextPrompt("q", context);
    expect(system).toContain(JSON.stringify(context));
  });

  it("states the intent-only constraint -- never a price, lot size, or stop", () => {
    const { system } = buildTradeTextPrompt("q", context);
    expect(system.toLowerCase()).toMatch(/never compute or output a price/);
  });

  it("instructs the model to output strict JSON with no markdown fences", () => {
    const { system } = buildTradeTextPrompt("q", context);
    expect(system.toLowerCase()).toContain("strict json");
    expect(system.toLowerCase()).toContain("no markdown fences");
  });

  it("instructs the model to only guess symbols from availableSymbols, else use unresolved", () => {
    const { system } = buildTradeTextPrompt("q", context);
    expect(system.toLowerCase()).toContain("unresolved");
  });

  it("states input may be any language", () => {
    const { system } = buildTradeTextPrompt("q", context);
    expect(system.toLowerCase()).toContain("any language");
  });

  it("is a pure function -- identical inputs produce identical output", () => {
    const first = buildTradeTextPrompt("Same sentence", context);
    const second = buildTradeTextPrompt("Same sentence", context);
    expect(first).toEqual(second);
  });

  it("reflects a different sentence in userMessage without changing the system prompt's shape", () => {
    const a = buildTradeTextPrompt("Sentence A", context);
    const b = buildTradeTextPrompt("Sentence B", context);
    expect(a.userMessage).not.toBe(b.userMessage);
    expect(a.system).toBe(b.system);
  });
});
