import { describe, expect, it } from "vitest";
import { forwardedToEa } from "../src/relay";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

describe("MODIFY_GRID", () => {
  it("is forwarded to the EA -- otherwise it would ACK green and never reach MT5", () => {
    expect(forwardedToEa).toContain("MODIFY_GRID");
  });

  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "MODIFY_GRID",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { orderId: "grid-1", outerSL: 1.19 },
      }).valid,
    ).toBe(true);
  });

  it("requires a non-empty orderId -- the edit is per grid, never account-wide", () => {
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", outerSL: 1.19 }).valid).toBe(true);
    expect(validatePayloadForType("MODIFY_GRID", { outerSL: 1.19 }).valid).toBe(false);
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "", outerSL: 1.19 }).valid).toBe(false);
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "x".repeat(65), outerSL: 1.19 }).valid).toBe(false);
  });

  it("rejects a payload that names a grid but changes nothing", () => {
    // A no-op still costs the EA a full sweep of every order and position it
    // owns, so the anyOf refuses it at the boundary.
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1" }).valid).toBe(false);
  });

  it("accepts each editable field on its own", () => {
    for (const change of [
      { outerSL: 1.19 },
      { tp1: 1.21 },
      { tp2: 1.22 },
      { tp3: 1.23 },
      { legVolumes: [{ level: 0, volume: 0.05 }] },
      { legPrices: [{ level: 0, price: 1.195 }] },
    ]) {
      expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", ...change }).valid).toBe(true);
    }
  });

  it("refuses to clear a stop loss, but allows clearing a take profit", () => {
    // Same asymmetry MODIFY_SL_TP enforces: a grid's stop can be moved but
    // never removed, while 0 is the documented "no fixed TP" value.
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", outerSL: 0 }).valid).toBe(false);
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", outerSL: -1 }).valid).toBe(false);
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", tp1: 0 }).valid).toBe(true);
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", tp1: -1 }).valid).toBe(false);
  });

  it("validates legVolumes entries structurally", () => {
    const withLegs = (legVolumes: unknown) => validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", legVolumes });

    expect(withLegs([{ level: 0, volume: 0.05 }, { level: 3, volume: 0.2 }]).valid).toBe(true);
    expect(withLegs([]).valid).toBe(false); // minItems: an empty list changes nothing
    expect(withLegs([{ level: 0 }]).valid).toBe(false);
    expect(withLegs([{ volume: 0.05 }]).valid).toBe(false);
    expect(withLegs([{ level: -1, volume: 0.05 }]).valid).toBe(false);
    expect(withLegs([{ level: 1.5, volume: 0.05 }]).valid).toBe(false);
    expect(withLegs([{ level: 0, volume: 0 }]).valid).toBe(false);
    expect(withLegs([{ level: 0, volume: 0.05, ticket: 12 }]).valid).toBe(false);
  });

  it("rejects unexpected fields", () => {
    // `volume` at the top level would read like a whole-grid resize, which is
    // not what this command does.
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", outerSL: 1.19, volume: 0.1 }).valid).toBe(false);
    // No override path: GRID_RISK_EXCEEDED is deliberately non-overridable.
    expect(
      validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", outerSL: 1.19, overrideGuard: "MARKET_REGIME_TRENDING" })
        .valid,
    ).toBe(false);
  });

  it("bounds level to [0, 999], the safe range of the EA's base-1000 magic-number encoding", () => {
    const withLegs = (legVolumes: unknown) => validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", legVolumes });

    expect(withLegs([{ level: 999, volume: 0.05 }]).valid).toBe(true);
    // 1000+ would overflow into the next gridId's digit position when the EA
    // decodes it (ParseGridMagic) -- a different grid's leg entirely.
    expect(withLegs([{ level: 1000, volume: 0.05 }]).valid).toBe(false);
  });

  it("allows resizing every leg of a max-size (500-level) grid in one call", () => {
    const legVolumes = Array.from({ length: 500 }, (_, level) => ({ level, volume: 0.01 }));
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", legVolumes }).valid).toBe(true);

    const tooMany = Array.from({ length: 501 }, (_, level) => ({ level, volume: 0.01 }));
    expect(validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", legVolumes: tooMany }).valid).toBe(false);
  });

  it("accepts a full edit combining every field", () => {
    expect(
      validatePayloadForType("MODIFY_GRID", {
        orderId: "grid-1",
        outerSL: 1.185,
        tp1: 1.21,
        tp2: 1.22,
        tp3: 1.23,
        legVolumes: [{ level: 2, volume: 0.15 }],
      }).valid,
    ).toBe(true);
  });

  it("validates legPrices (re-spacing) entries structurally", () => {
    const ok = (legPrices: unknown) => validatePayloadForType("MODIFY_GRID", { orderId: "grid-1", legPrices }).valid;
    expect(ok([{ level: 0, price: 1.195 }, { level: 1, price: 1.19 }])).toBe(true);
    expect(ok([])).toBe(false);
    expect(ok([{ level: 0 }])).toBe(false);
    expect(ok([{ price: 1.19 }])).toBe(false);
    expect(ok([{ level: 0, price: 0 }])).toBe(false);
    expect(ok([{ level: 0, price: -1 }])).toBe(false);
    expect(ok([{ level: 1000, price: 1.19 }])).toBe(false);
    expect(ok([{ level: 0, price: 1.19, volume: 0.1 }])).toBe(false);
  });
});
