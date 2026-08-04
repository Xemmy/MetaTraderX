import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

/**
 * The Multi-Timeframe Structure & POI Engine adds two app-originated types
 * that behave differently on purpose, and both halves of each are worth
 * pinning: the envelope's `type` enum has to accept them (or the request is
 * rejected before any handler runs), and their payload schemas have to stay
 * bare reads -- no order fields smuggled in alongside the symbol.
 *
 * GET_STRUCTURE_SNAPSHOT is answered by the bridge from cache.
 * REQUEST_STRUCTURE_ANALYSIS is relayed to the EA, which is exactly why its
 * `preset` enum matters: it is the boundary that stops a client asking the
 * terminal to read arbitrary history.
 */
describe("GET_STRUCTURE_SNAPSHOT envelope acceptance", () => {
  const envelope = {
    type: "GET_STRUCTURE_SNAPSHOT",
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: { symbol: "XAUUSD" },
  };

  it("accepts the type on the signed envelope", () => {
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  it("accepts it with an explicit accountId (multi-terminal routing)", () => {
    expect(validateEnvelopeShape({ ...envelope, accountId: "12345678" }).valid).toBe(true);
  });
});

describe("GET_STRUCTURE_SNAPSHOT payload schema", () => {
  it("accepts a bare symbol request", () => {
    expect(validatePayloadForType("GET_STRUCTURE_SNAPSHOT", { symbol: "XAUUSD" }).valid).toBe(true);
  });

  it("accepts a broker-suffixed symbol without normalizing its case", () => {
    expect(validatePayloadForType("GET_STRUCTURE_SNAPSHOT", { symbol: "XAUUSDm" }).valid).toBe(true);
  });

  it("rejects a missing symbol", () => {
    expect(validatePayloadForType("GET_STRUCTURE_SNAPSHOT", {}).valid).toBe(false);
  });

  it("rejects an empty symbol", () => {
    expect(validatePayloadForType("GET_STRUCTURE_SNAPSHOT", { symbol: "" }).valid).toBe(false);
  });

  it("rejects a symbol past the shared 16-character bound", () => {
    expect(validatePayloadForType("GET_STRUCTURE_SNAPSHOT", { symbol: "X".repeat(17) }).valid).toBe(false);
  });

  it("rejects order fields smuggled alongside the symbol", () => {
    const result = validatePayloadForType("GET_STRUCTURE_SNAPSHOT", { symbol: "XAUUSD", volume: 1.0 });
    expect(result.valid).toBe(false);
  });
});

describe("REQUEST_STRUCTURE_ANALYSIS envelope acceptance", () => {
  const envelope = {
    type: "REQUEST_STRUCTURE_ANALYSIS",
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: { symbol: "XAUUSD", preset: "SCALP" },
  };

  it("accepts the type on the signed envelope", () => {
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  it("accepts it with an explicit accountId", () => {
    expect(validateEnvelopeShape({ ...envelope, accountId: "12345678" }).valid).toBe(true);
  });
});

describe("REQUEST_STRUCTURE_ANALYSIS payload schema", () => {
  it.each(["SWING", "INTRADAY", "SCALP"])("accepts the %s preset", (preset) => {
    expect(validatePayloadForType("REQUEST_STRUCTURE_ANALYSIS", { symbol: "XAUUSD", preset }).valid).toBe(true);
  });

  it("accepts an optional requestId for reply correlation", () => {
    expect(
      validatePayloadForType("REQUEST_STRUCTURE_ANALYSIS", { symbol: "XAUUSD", preset: "SWING", requestId: "sr1a2b3c" })
        .valid
    ).toBe(true);
  });

  // The closed enum is the whole safety story for the one analysis message
  // that reaches MT5: without it a client could name any timeframe and drive
  // unbounded history reads on the terminal.
  it.each(["M1", "CUSTOM", "swing", "D1/H4/M15", ""])("rejects the unknown preset %j", (preset) => {
    expect(validatePayloadForType("REQUEST_STRUCTURE_ANALYSIS", { symbol: "XAUUSD", preset }).valid).toBe(false);
  });

  it("rejects a missing preset", () => {
    expect(validatePayloadForType("REQUEST_STRUCTURE_ANALYSIS", { symbol: "XAUUSD" }).valid).toBe(false);
  });

  it("rejects a missing symbol", () => {
    expect(validatePayloadForType("REQUEST_STRUCTURE_ANALYSIS", { preset: "SWING" }).valid).toBe(false);
  });

  it("rejects a requestId past its 32-character bound", () => {
    expect(
      validatePayloadForType("REQUEST_STRUCTURE_ANALYSIS", {
        symbol: "XAUUSD",
        preset: "SWING",
        requestId: "r".repeat(33),
      }).valid
    ).toBe(false);
  });

  it("rejects order fields smuggled alongside the request", () => {
    const result = validatePayloadForType("REQUEST_STRUCTURE_ANALYSIS", {
      symbol: "XAUUSD",
      preset: "SWING",
      volume: 1.0,
      stopLoss: 1900,
    });
    expect(result.valid).toBe(false);
  });
});
