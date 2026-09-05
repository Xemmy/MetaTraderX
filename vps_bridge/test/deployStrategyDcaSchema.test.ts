import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

describe("DEPLOY_STRATEGY_DCA envelope acceptance", () => {
  const envelope = {
    type: "DEPLOY_STRATEGY_DCA",
    timestamp: 1_700_000_000_000,
    nonce: "abcdefgh1234",
    signature: "a".repeat(64),
    payload: {
      deployId: "d1",
      symbol: "EURUSD",
      direction: "BUY",
      entryPrice: 1.085,
      totalRiskPercent: 2,
      maxAdds: 5,
      stepDistancePips: 20,
      slDistancePips: 30,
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

describe("DEPLOY_STRATEGY_DCA schema boundaries", () => {
  const basePayload = {
    deployId: "d1",
    symbol: "EURUSD",
    direction: "BUY",
    entryPrice: 1.085,
    totalRiskPercent: 2,
    maxAdds: 5,
    stepDistancePips: 20,
    slDistancePips: 30,
    takeProfitPips: 10,
  };

  it("accepts a fully specified payload", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", basePayload).valid).toBe(true);
  });

  it("accepts an optional trailingStop", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, trailingStop: true }).valid).toBe(true);
  });

  it("accepts slDistancePips LARGER than stepDistancePips -- unlike Martingale, DCA legs are meant to stack simultaneously", () => {
    expect(
      validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, stepDistancePips: 10, slDistancePips: 50 })
        .valid,
    ).toBe(true);
  });

  it.each([
    "deployId",
    "symbol",
    "direction",
    "entryPrice",
    "totalRiskPercent",
    "maxAdds",
    "stepDistancePips",
    "slDistancePips",
    "takeProfitPips",
  ])("rejects a payload missing %s", (field) => {
    const payload: Record<string, unknown> = { ...basePayload };
    delete payload[field];
    const result = validatePayloadForType("DEPLOY_STRATEGY_DCA", payload);
    expect(result.valid).toBe(false);
    expect(result.errors?.join(" ")).toMatch(new RegExp(field));
  });

  it("rejects an unknown field rather than silently dropping it", () => {
    const result = validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, extraField: 1 });
    expect(result.valid).toBe(false);
  });

  it("rejects a lotMultiplier field outright -- DCA legs are never multiplied, enforced structurally not just by convention", () => {
    const result = validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, lotMultiplier: 1.5 });
    expect(result.valid).toBe(false);
  });

  it("rejects direction values other than BUY/SELL", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, direction: "LONG" }).valid).toBe(false);
  });

  it("rejects a zero or negative entryPrice", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, entryPrice: 0 }).valid).toBe(false);
  });

  it("caps totalRiskPercent at 20, matching Strategy X Grid", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, totalRiskPercent: 20 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, totalRiskPercent: 20.1 }).valid).toBe(
      false,
    );
  });

  it("rejects a zero or negative totalRiskPercent", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, totalRiskPercent: 0 }).valid).toBe(false);
  });

  it("bounds maxAdds to the EA's DCA_MAX_ADDS array bound (15), minimum 1", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, maxAdds: 1 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, maxAdds: 15 }).valid).toBe(true);
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, maxAdds: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, maxAdds: 16 }).valid).toBe(false);
  });

  it("rejects a non-integer maxAdds", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, maxAdds: 4.5 }).valid).toBe(false);
  });

  it("rejects a zero or negative stepDistancePips/slDistancePips/takeProfitPips", () => {
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, stepDistancePips: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, slDistancePips: 0 }).valid).toBe(false);
    expect(validatePayloadForType("DEPLOY_STRATEGY_DCA", { ...basePayload, takeProfitPips: 0 }).valid).toBe(false);
  });

  it("is on the forwarded-to-EA allowlist (a validated deploy that never reaches the EA is a silent no-op)", () => {
    expect(forwardedToEa).toContain("DEPLOY_STRATEGY_DCA");
  });
});
