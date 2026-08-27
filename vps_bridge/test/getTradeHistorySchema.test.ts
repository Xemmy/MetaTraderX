import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

/**
 * GET_TRADE_HISTORY is answered by the bridge itself from that account's own
 * append-only journal file (persistence/tradeJournal.ts), same "bridge-native
 * read" stance as GET_AVAILABLE_SYMBOLS/GET_NEWS -- the two halves of its
 * wiring worth pinning are the envelope's `type` enum accepting it, and the
 * payload schema accepting its optional filters while rejecting anything
 * unexpected.
 */
describe("GET_TRADE_HISTORY envelope acceptance", () => {
  const envelope = {
    type: "GET_TRADE_HISTORY",
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: {},
  };

  it("accepts the type on the signed envelope", () => {
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  it("accepts it with an explicit accountId (multi-terminal routing)", () => {
    expect(validateEnvelopeShape({ ...envelope, accountId: "12345678" }).valid).toBe(true);
  });

  // Answered directly by the bridge (wsServer.ts's sendTradeHistory) from
  // that account's own journal file -- the EA has no concept of a trade
  // journal at all and never sees this message.
  it("is not in relay.ts's forwardedToEa list", () => {
    expect(forwardedToEa).not.toContain("GET_TRADE_HISTORY");
  });
});

describe("GET_TRADE_HISTORY payload schema", () => {
  it("accepts an empty payload -- all filters are optional", () => {
    expect(validatePayloadForType("GET_TRADE_HISTORY", {}).valid).toBe(true);
  });

  it("accepts a symbol filter alone", () => {
    expect(validatePayloadForType("GET_TRADE_HISTORY", { symbol: "EURUSD" }).valid).toBe(true);
  });

  it("accepts since and limit together", () => {
    expect(validatePayloadForType("GET_TRADE_HISTORY", { since: 1_700_000_000_000, limit: 50 }).valid).toBe(true);
  });

  it("accepts all three filters at once", () => {
    const result = validatePayloadForType("GET_TRADE_HISTORY", { symbol: "XAUUSD", since: 0, limit: 1000 });
    expect(result.valid).toBe(true);
  });

  it("rejects a limit above the 1000 hard cap", () => {
    expect(validatePayloadForType("GET_TRADE_HISTORY", { limit: 1001 }).valid).toBe(false);
  });

  it("rejects a limit of 0", () => {
    expect(validatePayloadForType("GET_TRADE_HISTORY", { limit: 0 }).valid).toBe(false);
  });

  it("rejects a non-integer limit", () => {
    expect(validatePayloadForType("GET_TRADE_HISTORY", { limit: 12.5 }).valid).toBe(false);
  });

  it("rejects a negative since", () => {
    expect(validatePayloadForType("GET_TRADE_HISTORY", { since: -1 }).valid).toBe(false);
  });

  it("rejects an unexpected field", () => {
    expect(validatePayloadForType("GET_TRADE_HISTORY", { accountId: "should-not-be-here" }).valid).toBe(false);
  });
});
