import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

describe("SET_GRID_RUN_MODE", () => {
  const base = { orderId: "deploy-1", giveBackEnabled: false, trailingStop: true };

  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "SET_GRID_RUN_MODE",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: base,
      }).valid,
    ).toBe(true);
  });

  it("requires a non-empty orderId -- the rule is per grid, never account-wide", () => {
    expect(validatePayloadForType("SET_GRID_RUN_MODE", base).valid).toBe(true);
    expect(validatePayloadForType("SET_GRID_RUN_MODE", { giveBackEnabled: false, trailingStop: true }).valid).toBe(false);
    expect(validatePayloadForType("SET_GRID_RUN_MODE", { ...base, orderId: "" }).valid).toBe(false);
    expect(validatePayloadForType("SET_GRID_RUN_MODE", { ...base, orderId: "x".repeat(65) }).valid).toBe(false);
  });

  it("requires BOTH booleans, so the app and the EA can never half-agree about the lock", () => {
    expect(validatePayloadForType("SET_GRID_RUN_MODE", { orderId: "d", giveBackEnabled: false }).valid).toBe(false);
    expect(validatePayloadForType("SET_GRID_RUN_MODE", { orderId: "d", trailingStop: true }).valid).toBe(false);
  });

  it("rejects non-boolean flags rather than coercing them", () => {
    expect(validatePayloadForType("SET_GRID_RUN_MODE", { ...base, giveBackEnabled: "false" }).valid).toBe(false);
    expect(validatePayloadForType("SET_GRID_RUN_MODE", { ...base, trailingStop: 1 }).valid).toBe(false);
  });

  it("rejects unexpected fields", () => {
    expect(validatePayloadForType("SET_GRID_RUN_MODE", { ...base, giveBackPercent: 40 }).valid).toBe(false);
  });

  it("accepts re-enabling the lock, which is the same command in reverse", () => {
    expect(
      validatePayloadForType("SET_GRID_RUN_MODE", { orderId: "deploy-1", giveBackEnabled: true, trailingStop: false })
        .valid,
    ).toBe(true);
  });
});
