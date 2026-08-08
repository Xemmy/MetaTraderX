import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const ok = (payload: Record<string, unknown>) =>
  validatePayloadForType("START_PROFIT_CYCLE", { targetTicket: "7001", ...payload }).valid;

describe("START_PROFIT_CYCLE", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "START_PROFIT_CYCLE",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { targetTicket: "7001" },
      }).valid,
    ).toBe(true);
  });

  it("reaches the EA -- a type absent from forwardedToEa is silently dropped", () => {
    // The failure mode tsc cannot see: adding a MessageType and a schema
    // without adding it here compiles perfectly and then drops every
    // command at runtime.
    expect(forwardedToEa).toContain("START_PROFIT_CYCLE");
    expect(forwardedToEa).toContain("STOP_PROFIT_CYCLE");
  });

  it("requires a targetTicket and nothing else", () => {
    expect(validatePayloadForType("START_PROFIT_CYCLE", { targetTicket: "7001" }).valid).toBe(true);
    expect(validatePayloadForType("START_PROFIT_CYCLE", {}).valid).toBe(false);
  });

  it("takes the ticket as a decimal STRING, because MT5 tickets outgrow a JSON number", () => {
    // 64-bit tickets exceed Number.MAX_SAFE_INTEGER, and a ticket that
    // silently loses precision shaves the wrong position.
    expect(ok({})).toBe(true);
    expect(validatePayloadForType("START_PROFIT_CYCLE", { targetTicket: 7001 }).valid).toBe(false);
    expect(validatePayloadForType("START_PROFIT_CYCLE", { targetTicket: "70a1" }).valid).toBe(false);
    expect(validatePayloadForType("START_PROFIT_CYCLE", { targetTicket: "-7001" }).valid).toBe(false);
    expect(validatePayloadForType("START_PROFIT_CYCLE", { targetTicket: "" }).valid).toBe(false);
    // A ticket wider than Number.MAX_SAFE_INTEGER still round-trips.
    expect(validatePayloadForType("START_PROFIT_CYCLE", { targetTicket: "9007199254740993" }).valid).toBe(true);
  });

  it("bounds the reinvestment ratio strictly below 1.0", () => {
    // Reinvesting everything leaves nothing behind a losing streak, which
    // is the situation the buffer exists for.
    expect(ok({ reinvestmentRatio: 0.8 })).toBe(true);
    expect(ok({ reinvestmentRatio: 0.95 })).toBe(true);
    expect(ok({ reinvestmentRatio: 1.0 })).toBe(false);
    expect(ok({ reinvestmentRatio: 0.05 })).toBe(false);
  });

  it("refuses a zero or negative scalp volume", () => {
    expect(ok({ scalpVolume: 0.01 })).toBe(true);
    expect(ok({ scalpVolume: 0 })).toBe(false);
    expect(ok({ scalpVolume: -0.01 })).toBe(false);
    expect(ok({ scalpVolume: 50 })).toBe(false);
  });

  it("allows a zero scalp-loss limit -- that is how the abort is turned off", () => {
    // 0 opts all the way out and makes the trader the only stop. The app
    // is responsible for saying which applies rather than implying one.
    expect(ok({ maxScalpLossMoney: 0 })).toBe(true);
    expect(ok({ maxScalpLossMoney: 50 })).toBe(true);
    expect(ok({ maxScalpLossMoney: -1 })).toBe(false);
  });

  it("bounds the ATR grid multiple and the TP multiple", () => {
    expect(ok({ atrGridMult: 1.5 })).toBe(true);
    expect(ok({ atrGridMult: 0.1 })).toBe(false);
    expect(ok({ atrGridMult: 25 })).toBe(false);
    expect(ok({ tpAtrMult: 1 })).toBe(true);
    expect(ok({ tpAtrMult: 0 })).toBe(false);
    expect(ok({ tpAtrMult: 1.5 })).toBe(false);
  });

  it("REFUSES to carry a scalp direction", () => {
    // The ladder is direction-neutral by construction, and that is what
    // stops it deepening the very position it is paying down. A field
    // expressing a directional preference would break the property, so it
    // is unrepresentable rather than merely discouraged -- the same
    // technique that keeps side/volume off RESCUE_HEDGE.
    expect(ok({ side: "BUY" })).toBe(false);
    expect(ok({ direction: "SELL" })).toBe(false);
    expect(ok({ scalpDirection: "BUY" })).toBe(false);
  });

  it("REFUSES to carry adxMax", () => {
    // The trend filter is the entire defence against range-scalping a
    // trend. Its ceiling stays a const in the EA, where no wire message
    // can widen the safety envelope -- same reasoning that keeps
    // minSlSpreadMult off SET_EA_CONFIG.
    expect(ok({ adxMax: 60 })).toBe(false);
  });

  it("REFUSES any field that would close the target outright", () => {
    // Shaving is the only thing that ever touches the target position.
    expect(ok({ closeTarget: true })).toBe(false);
    expect(ok({ targetVolume: 0.5 })).toBe(false);
  });
});

describe("STOP_PROFIT_CYCLE", () => {
  it("takes a ticket and nothing else", () => {
    expect(validatePayloadForType("STOP_PROFIT_CYCLE", { targetTicket: "7001" }).valid).toBe(true);
    expect(validatePayloadForType("STOP_PROFIT_CYCLE", {}).valid).toBe(false);
  });

  it("REFUSES to ask for the remaining position to be closed", () => {
    // Stopping an amortization is not a request to realize what is left of
    // the loss. CLOSE_POSITION and REDUCE_POSITION exist for a trader who
    // does want that, and they say so on the button.
    expect(validatePayloadForType("STOP_PROFIT_CYCLE", { targetTicket: "7001", closeTarget: true }).valid).toBe(false);
    expect(validatePayloadForType("STOP_PROFIT_CYCLE", { targetTicket: "7001", flatten: true }).valid).toBe(false);
  });
});
