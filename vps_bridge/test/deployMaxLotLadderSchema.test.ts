import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";
import { checkMaxLotLadderMargin, isLadderDrawdownOverride } from "../src/risk/maxLotLadderGuard";
import { isOverridden } from "../src/risk/overridableGuards";

const base = {
  ladderId: "L1",
  symbol: "EURUSD",
  direction: "BUY",
  slPrice: 1.083,
  riskPercent: 100,
  lotPerLevel: 0.01,
  levels: [1.0852, 1.0851, 1.085],
  refPrice: 1.0852,
};
const ok = (payload: Record<string, unknown>) => validatePayloadForType("DEPLOY_MAX_LOT_LADDER", payload).valid;

describe("DEPLOY_MAX_LOT_LADDER schema", () => {
  it("accepts the signed envelope", () => {
    expect(
      validateEnvelopeShape({
        type: "DEPLOY_MAX_LOT_LADDER",
        timestamp: 1_700_000_000_000,
        nonce: "abcdefgh1234",
        signature: "a".repeat(64),
        payload: base,
      }).valid,
    ).toBe(true);
  });

  it("is actually forwarded to the EA", () => {
    expect(forwardedToEa).toContain("DEPLOY_MAX_LOT_LADDER");
  });

  it("accepts a well-formed Full and Half ladder", () => {
    expect(ok(base)).toBe(true);
    expect(ok({ ...base, riskPercent: 50 })).toBe(true);
  });

  it("only accepts the two offered risk sizes -- no 300% ladder from a stray value", () => {
    expect(ok({ ...base, riskPercent: 75 })).toBe(false);
    expect(ok({ ...base, riskPercent: 300 })).toBe(false);
  });

  it("bounds levels to 1..500 -- the EA's base-1000 magic encoding", () => {
    expect(ok({ ...base, levels: [] })).toBe(false);
    expect(ok({ ...base, levels: Array.from({ length: 500 }, () => 1.08) })).toBe(true);
    expect(ok({ ...base, levels: Array.from({ length: 501 }, () => 1.08) })).toBe(false);
    expect(ok({ ...base, levels: [1.08, 0] })).toBe(false);
  });

  it("bounds lotPerLevel to (0, 1] -- each order is meant to be the broker minimum", () => {
    expect(ok({ ...base, lotPerLevel: 0 })).toBe(false);
    expect(ok({ ...base, lotPerLevel: 1.5 })).toBe(false);
  });

  it("requires the stop, direction and reference price", () => {
    for (const key of ["slPrice", "direction", "refPrice", "levels", "ladderId"]) {
      const { [key]: _omit, ...rest } = base as Record<string, unknown>;
      expect(ok(rest)).toBe(false);
    }
  });

  it("only accepts the drawdown code as an override, and rejects unknown properties", () => {
    expect(ok({ ...base, overrideGuard: "DRAWDOWN_LIMIT_EXCEEDED" })).toBe(true);
    expect(ok({ ...base, overrideGuard: "DAILY_LOSS_LIMIT_EXCEEDED" })).toBe(false);
    expect(ok({ ...base, takeProfit: 1.09 })).toBe(false);
  });
});

describe("isLadderDrawdownOverride", () => {
  it("waives the drawdown guard only for a FULL ladder that asked for it", () => {
    expect(isLadderDrawdownOverride({ riskPercent: 100, overrideGuard: "DRAWDOWN_LIMIT_EXCEEDED" })).toBe(true);
    expect(isLadderDrawdownOverride({ riskPercent: 50, overrideGuard: "DRAWDOWN_LIMIT_EXCEEDED" })).toBe(false);
    expect(isLadderDrawdownOverride({ riskPercent: 100 })).toBe(false);
  });

  it("does not make the drawdown guard generally overridable", () => {
    expect(isOverridden("DRAWDOWN_LIMIT_EXCEEDED", "DRAWDOWN_LIMIT_EXCEEDED")).toBe(false);
  });
});

describe("checkMaxLotLadderMargin", () => {
  const meta = { name: "EURUSD", contractSize: 100_000 };

  it("allows a ladder whose all-filled margin fits free margin", () => {
    // 3 x 0.01 x 100000 x ~1.085 / 500 = ~6.51
    const r = checkMaxLotLadderMargin({ ...base, freeMargin: 200, leverage: 500, symbolMeta: meta });
    expect(r.allowed).toBe(true);
    expect(r.requiredMargin).toBeCloseTo(6.51, 1);
  });

  it("rejects a ladder that needs more margin than is free", () => {
    const levels = Array.from({ length: 173 }, () => 1.085);
    const r = checkMaxLotLadderMargin({ ...base, levels, freeMargin: 200, leverage: 500, symbolMeta: meta });
    expect(r.allowed).toBe(false);
    expect(r.reason).toContain("173 order(s)");
  });

  it("fails open when the cached symbol is a different one -- its contract size would mislead", () => {
    const levels = Array.from({ length: 173 }, () => 1.085);
    const r = checkMaxLotLadderMargin({
      ...base,
      levels,
      freeMargin: 200,
      leverage: 500,
      symbolMeta: { name: "XAUUSD", contractSize: 100 },
    });
    expect(r.allowed).toBe(true);
  });

  it("fails open when free margin or leverage is unknown", () => {
    expect(checkMaxLotLadderMargin({ ...base, leverage: 500, symbolMeta: meta }).allowed).toBe(true);
    expect(checkMaxLotLadderMargin({ ...base, freeMargin: 1, symbolMeta: meta }).allowed).toBe(true);
  });
});
