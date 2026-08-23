import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

/**
 * GET_NEWS is answered by the bridge itself from its own global news cache
 * (docs/NEWS_FEED_PLAN.md), same stance as GET_AVAILABLE_SYMBOLS: the two
 * halves of its wiring worth pinning are the envelope's `type` enum
 * accepting it, and the payload schema staying a bare read request with no
 * fields at all.
 */
describe("GET_NEWS envelope acceptance", () => {
  const envelope = {
    type: "GET_NEWS",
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

  // Answered directly by the bridge (wsServer.ts's sendNewsFeed) from its
  // own global cache -- the EA has no concept of news at all and never
  // sees this message.
  it("is not in relay.ts's forwardedToEa list", () => {
    expect(forwardedToEa).not.toContain("GET_NEWS");
  });
});

describe("GET_NEWS payload schema", () => {
  it("accepts an empty payload", () => {
    expect(validatePayloadForType("GET_NEWS", {}).valid).toBe(true);
  });

  it("rejects any field at all -- this request carries none", () => {
    const result = validatePayloadForType("GET_NEWS", { symbol: "EURUSD" });
    expect(result.valid).toBe(false);
  });
});
