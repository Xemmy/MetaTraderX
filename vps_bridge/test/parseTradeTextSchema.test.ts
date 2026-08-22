import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const validContext = {
  balance: 10_000,
  currency: "USD",
  availableSymbols: ["XAUUSD", "EURUSD", "AUDUSD", "USDJPY"],
};

describe("PARSE_TRADE_TEXT envelope acceptance", () => {
  const envelope = {
    type: "PARSE_TRADE_TEXT",
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: { text: "sell gold eurusd audusd and buy usdjpy and risk 2% per trade", context: validContext },
  };

  it("accepts the type on the signed envelope", () => {
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  it("accepts it with an explicit accountId (multi-terminal routing)", () => {
    expect(validateEnvelopeShape({ ...envelope, accountId: "12345678" }).valid).toBe(true);
  });

  // Answered directly by the bridge (wsServer.ts), same stance as
  // Q_ASSISTANT -- the EA has nothing to do with parsing a sentence.
  it("is not in relay.ts's forwardedToEa list", () => {
    expect(forwardedToEa).not.toContain("PARSE_TRADE_TEXT");
  });
});

describe("PARSE_TRADE_TEXT payload schema", () => {
  it("accepts well-formed text and context", () => {
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { text: "buy gold, risk 1%", context: validContext }).valid).toBe(
      true
    );
  });

  it("accepts a context with an empty availableSymbols list", () => {
    const emptyContext = { ...validContext, availableSymbols: [] };
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { text: "buy gold", context: emptyContext }).valid).toBe(true);
  });

  it("accepts null balance/currency", () => {
    const nullContext = { ...validContext, balance: null, currency: null };
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { text: "buy gold", context: nullContext }).valid).toBe(true);
  });

  it("rejects a missing text", () => {
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { context: validContext }).valid).toBe(false);
  });

  it("rejects an empty text", () => {
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { text: "", context: validContext }).valid).toBe(false);
  });

  it("rejects text past the 1000-character bound", () => {
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { text: "t".repeat(1001), context: validContext }).valid).toBe(
      false
    );
  });

  it("accepts text at exactly the 1000-character bound", () => {
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { text: "t".repeat(1000), context: validContext }).valid).toBe(
      true
    );
  });

  it("rejects a missing context", () => {
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { text: "buy gold" }).valid).toBe(false);
  });

  it("rejects a context missing a required field", () => {
    const { balance: _balance, ...withoutBalance } = validContext;
    expect(validatePayloadForType("PARSE_TRADE_TEXT", { text: "buy gold", context: withoutBalance }).valid).toBe(false);
  });

  it("rejects an unknown top-level field smuggled alongside text", () => {
    expect(
      validatePayloadForType("PARSE_TRADE_TEXT", { text: "buy gold", context: validContext, volume: 1.0 }).valid
    ).toBe(false);
  });

  it("rejects an unknown field inside context", () => {
    expect(
      validatePayloadForType("PARSE_TRADE_TEXT", {
        text: "buy gold",
        context: { ...validContext, hmacSecret: "leaked" },
      }).valid
    ).toBe(false);
  });

  it("rejects more than 200 availableSymbols", () => {
    const availableSymbols = Array.from({ length: 201 }, (_, i) => `SYM${i}`);
    expect(
      validatePayloadForType("PARSE_TRADE_TEXT", { text: "buy gold", context: { ...validContext, availableSymbols } })
        .valid
    ).toBe(false);
  });
});
