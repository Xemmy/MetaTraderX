import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

/**
 * Envelope-level acceptance, kept as its own describe block for the same
 * reason as deployStrategyTrendSchema.test.ts's: envelope.schema.ts's `type`
 * enum is a separate list from validator.ts's payloadValidators map, and a
 * type added to only one of them would pass validatePayloadForType alone
 * while still being rejected at the envelope check on a real message.
 */
describe("DEPLOY_STRATEGY_MARTINGALE envelope acceptance", () => {
  const envelope = {
    type: "DEPLOY_STRATEGY_MARTINGALE",
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: {
      deployId: "d1",
      symbol: "EURUSD",
      direction: "BUY",
      entryPrice: 1.085,
      totalRiskPercent: 2,
      lotMultiplier: 1.5,
      maxSteps: 4,
      stepDistancePips: 20,
      slDistancePips: 15,
      takeProfitPips: 10,
    },
  };

  it("accepts the type on the signed envelope", () => {
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  it("accepts it with an explicit accountId (multi-terminal routing)", () => {
    expect(validateEnvelopeShape({ ...envelope, accountId: "12345678" }).valid).toBe(true);
  });
});

describe("DEPLOY_STRATEGY_MARTINGALE schema boundaries", () => {
  const basePayload = {
    deployId: "d1",
    symbol: "EURUSD",
    direction: "BUY",
    entryPrice: 1.085,
    totalRiskPercent: 2,
    lotMultiplier: 1.5,
    maxSteps: 4,
    stepDistancePips: 20,
    slDistancePips: 15,
    takeProfitPips: 10,
  };

  it("accepts a fully specified payload", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", basePayload).valid).toBe(true);
  });

  it("accepts an optional trailingStop", () => {
    expect(
      validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, trailingStop: true }).valid,
    ).toBe(true);
  });

  it.each([
    "deployId",
    "symbol",
    "direction",
    "entryPrice",
    "totalRiskPercent",
    "lotMultiplier",
    "maxSteps",
    "stepDistancePips",
    "slDistancePips",
    "takeProfitPips",
  ])("rejects a payload missing %s", (field) => {
    const payload: Record<string, unknown> = { ...basePayload };
    delete payload[field];
    const result = validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", payload);
    expect(result.valid).toBe(false);
    expect(result.errors?.join(" ")).toMatch(new RegExp(field));
  });

  it("rejects an unknown field rather than silently dropping it", () => {
    const result = validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, extraField: 1 });
    expect(result.valid).toBe(false);
  });

  it("rejects direction values other than BUY/SELL", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, direction: "LONG" }).valid).toBe(
      false,
    );
  });

  it("rejects a zero or negative entryPrice", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, entryPrice: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, entryPrice: -1 }).valid).toBe(
      false,
    );
  });

  it("caps totalRiskPercent at 10 -- half of Strategy X Grid's 20, given multiplied sizing", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, totalRiskPercent: 10 }).valid).toBe(
      true,
    );
    expect(
      validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, totalRiskPercent: 10.1 }).valid,
    ).toBe(false);
  });

  it("rejects a zero or negative totalRiskPercent", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, totalRiskPercent: 0 }).valid).toBe(
      false,
    );
  });

  it("requires lotMultiplier to genuinely multiply (rejects 1.0, the no-op value)", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, lotMultiplier: 1.0 }).valid).toBe(
      false,
    );
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, lotMultiplier: 1.1 }).valid).toBe(
      true,
    );
  });

  it("caps lotMultiplier at 3.0, deliberately under classic doubling", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, lotMultiplier: 3.0 }).valid).toBe(
      true,
    );
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, lotMultiplier: 3.01 }).valid).toBe(
      false,
    );
  });

  it("bounds maxSteps to the EA's MARTINGALE_MAX_STEPS array bound (10), minimum 2", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, maxSteps: 2 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, maxSteps: 10 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, maxSteps: 1 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, maxSteps: 11 }).valid).toBe(false);
  });

  it("rejects a non-integer maxSteps", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, maxSteps: 4.5 }).valid).toBe(false);
  });

  it("rejects a zero or negative stepDistancePips/slDistancePips/takeProfitPips", () => {
    expect(
      validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, stepDistancePips: 0 }).valid,
    ).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, slDistancePips: 0 }).valid).toBe(
      false,
    );
    expect(validatePayloadForType("DEPLOY_STRATEGY_MARTINGALE", { ...basePayload, takeProfitPips: 0 }).valid).toBe(
      false,
    );
  });

  it("is on the forwarded-to-EA allowlist (a validated deploy that never reaches the EA is a silent no-op)", () => {
    expect(forwardedToEa).toContain("DEPLOY_STRATEGY_MARTINGALE");
  });
});
