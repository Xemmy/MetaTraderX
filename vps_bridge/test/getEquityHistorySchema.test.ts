import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

/**
 * GET_EQUITY_HISTORY is answered by the bridge itself from the samples it
 * recorded (persistence/equityJournal.ts), the same "bridge-native read"
 * stance as GET_TRADE_HISTORY. Pinned here: the envelope accepts the type,
 * the relay does not forward it, and the payload's bounds hold.
 */
describe("GET_EQUITY_HISTORY envelope acceptance", () => {
  const envelope = {
    type: "GET_EQUITY_HISTORY",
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

  // The EA keeps no history and never sees this message: wsServer.ts's
  // sendEquityHistory answers it.
  it("is not in relay.ts's forwardedToEa list", () => {
    expect(forwardedToEa).not.toContain("GET_EQUITY_HISTORY");
  });
});

describe("GET_EQUITY_HISTORY payload schema", () => {
  const valid = (payload: unknown) => validatePayloadForType("GET_EQUITY_HISTORY", payload).valid;

  it("accepts an empty payload -- every field is optional", () => {
    expect(valid({})).toBe(true);
  });

  it("accepts all three fields at once", () => {
    expect(valid({ since: 1_700_000_000_000, maxPoints: 400, dayOffsetMinutes: 120 })).toBe(true);
  });

  it("accepts since = 0 (everything on file) and rejects a negative one", () => {
    expect(valid({ since: 0 })).toBe(true);
    expect(valid({ since: -1 })).toBe(false);
  });

  it("bounds maxPoints to 10..2000 -- a usability ceiling, not a safety one", () => {
    expect(valid({ maxPoints: 10 })).toBe(true);
    expect(valid({ maxPoints: 2000 })).toBe(true);
    expect(valid({ maxPoints: 9 })).toBe(false);
    expect(valid({ maxPoints: 2001 })).toBe(false);
  });

  it("rejects a fractional maxPoints", () => {
    expect(valid({ maxPoints: 99.5 })).toBe(false);
  });

  it("bounds dayOffsetMinutes to real time zones, UTC-12:00 to UTC+14:00", () => {
    expect(valid({ dayOffsetMinutes: -720 })).toBe(true);
    expect(valid({ dayOffsetMinutes: 840 })).toBe(true);
    expect(valid({ dayOffsetMinutes: 0 })).toBe(true);
    expect(valid({ dayOffsetMinutes: -721 })).toBe(false);
    expect(valid({ dayOffsetMinutes: 841 })).toBe(false);
  });

  it("rejects a fractional dayOffsetMinutes", () => {
    expect(valid({ dayOffsetMinutes: 30.5 })).toBe(false);
  });

  it("rejects an unexpected field", () => {
    expect(valid({ accountId: "should-not-be-here" })).toBe(false);
    expect(valid({ symbol: "XAUUSD" })).toBe(false);
  });
});
