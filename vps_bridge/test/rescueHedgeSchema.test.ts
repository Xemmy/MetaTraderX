import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

describe("RESCUE_HEDGE", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "RESCUE_HEDGE",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { mode: "ARM", ticket: 7001 },
      }).valid,
    ).toBe(true);
  });

  it("requires a mode and a ticket", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM" }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { ticket: 1 }).valid).toBe(false);
  });

  it("accepts each of the four modes and nothing else", () => {
    for (const mode of ["ARM", "RELEASE", "FLATTEN_HEDGE", "FLATTEN_BOTH"]) {
      expect(validatePayloadForType("RESCUE_HEDGE", { mode, ticket: 1 }).valid).toBe(true);
    }
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "CANCEL", ticket: 1 }).valid).toBe(false);
  });

  it("rejects a ticket that is not a positive integer", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 0 }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: -1 }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1.5 }).valid).toBe(false);
  });

  // The three omissions below are safety properties enforced by the shape of
  // the message rather than by validation logic: if any of them could be
  // named on the wire, a client could ask the EA to average down, to
  // over-hedge, or to place a stop on the wrong side of an entry it cannot
  // see. additionalProperties: false is what makes that unrepresentable.
  it("refuses to carry a side -- the hedge direction is derived EA-side", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, side: "SELL" }).valid).toBe(false);
  });

  it("refuses to carry a volume -- it is derived and capped at the host's", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, volume: 5.0 }).valid).toBe(false);
  });

  it("refuses to carry an absolute stop price -- only a pip distance", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, sl: 3990 }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeSl: 3990 }).valid).toBe(false);
  });

  it("caps hedgeRatio at 1.0, so a hedge can never exceed the position it protects", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeRatio: 1 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeRatio: 0.5 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeRatio: 1.01 }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeRatio: 0 }).valid).toBe(false);
  });

  it("requires a non-zero stop distance -- a hedge without a stop is never submitted", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeSlDistance: 15 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeSlDistance: 0 }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeSlDistance: -15 }).valid).toBe(false);
  });

  it("still accepts the deprecated hedgeSlUsd spelling, bounded identically", () => {
    // Kept for one release. Dropping it in the same change as the rename
    // would mean a version-skewed app and EA silently losing the field, and
    // a rescue arming on a stop nobody chose is worse than a bad name.
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeSlUsd: 15 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeSlUsd: 0 }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, hedgeSlUsd: -15 }).valid).toBe(false);
  });

  it("ACCEPTS a negative net target", () => {
    // "Get me out at -50 instead of -200" is the honest and most achievable
    // ask. Refusing it would push traders toward targets they cannot reach.
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, netTargetMoney: -50 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, netTargetMoney: 0 }).valid).toBe(true);
  });

  it("allows an abortLossMoney of 0, meaning no automatic abort", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, abortLossMoney: 0 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, abortLossMoney: 300 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, abortLossMoney: -1 }).valid).toBe(false);
  });

  it("bounds maxCycles", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, maxCycles: 10 }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, maxCycles: 0 }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, maxCycles: 21 }).valid).toBe(false);
  });

  it("rejects unknown properties outright", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, martingale: true }).valid).toBe(false);
  });

  it("bounds harvestGiveBackPct to (0, 100]", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, harvestGiveBackPct: 35 }).valid).toBe(
      true,
    );
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, harvestGiveBackPct: 100 }).valid).toBe(
      true,
    );
    // 0 means "disable the ratchet", which is expressed by omitting the
    // field entirely (see harvestMoney) -- so 0 itself is not a valid value.
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, harvestGiveBackPct: 0 }).valid).toBe(
      false,
    );
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, harvestGiveBackPct: 101 }).valid).toBe(
      false,
    );
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, harvestGiveBackPct: -1 }).valid).toBe(
      false,
    );
  });

  it("accepts deleverage as the only boolean field on this schema, and rejects a non-boolean", () => {
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverage: true }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverage: false }).valid).toBe(true);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverage: "true" }).valid).toBe(false);
    expect(validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverage: 1 }).valid).toBe(false);
  });

  it("bounds deleverageReinvestPct to [0, 95] -- never 100, so a shave can never spend everything it earns", () => {
    expect(
      validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverageReinvestPct: 0 }).valid,
    ).toBe(true);
    expect(
      validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverageReinvestPct: 80 }).valid,
    ).toBe(true);
    expect(
      validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverageReinvestPct: 95 }).valid,
    ).toBe(true);
    expect(
      validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverageReinvestPct: 96 }).valid,
    ).toBe(false);
    expect(
      validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverageReinvestPct: 100 }).valid,
    ).toBe(false);
    expect(
      validatePayloadForType("RESCUE_HEDGE", { mode: "ARM", ticket: 1, deleverageReinvestPct: -1 }).valid,
    ).toBe(false);
  });

  it("accepts an ARM carrying all three ratchet/deleveraging fields together", () => {
    expect(
      validatePayloadForType("RESCUE_HEDGE", {
        mode: "ARM",
        ticket: 1,
        harvestMoney: 25,
        harvestGiveBackPct: 35,
        deleverage: true,
        deleverageReinvestPct: 80,
      }).valid,
    ).toBe(true);
  });
});

describe("REDUCE_POSITION", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "REDUCE_POSITION",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: { ticket: 7001, percent: 50 },
      }).valid,
    ).toBe(true);
  });

  it("requires both a ticket and a percent", () => {
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 1, percent: 50 }).valid).toBe(true);
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 1 }).valid).toBe(false);
    expect(validatePayloadForType("REDUCE_POSITION", { percent: 50 }).valid).toBe(false);
  });

  it("bounds percent to (0, 100]", () => {
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 1, percent: 100 }).valid).toBe(true);
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 1, percent: 0.1 }).valid).toBe(true);
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 1, percent: 0 }).valid).toBe(false);
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 1, percent: 101 }).valid).toBe(false);
  });

  it("requires a positive integer ticket", () => {
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 0, percent: 50 }).valid).toBe(false);
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 1.5, percent: 50 }).valid).toBe(false);
  });

  it("rejects unknown properties", () => {
    expect(validatePayloadForType("REDUCE_POSITION", { ticket: 1, percent: 50, symbol: "XAUUSD" }).valid).toBe(false);
  });
});
