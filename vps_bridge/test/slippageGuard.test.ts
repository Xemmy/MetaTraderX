import { describe, expect, it } from "vitest";
import { checkSlippage, pipSizeFromDigits } from "../src/risk/slippageGuard";
import { config } from "../src/config";

/**
 * checkSlippage is the Bridge Safety Rule (CLAUDE.md Phase 6): rejects an
 * EXECUTE_ORDER whose client-observed price has drifted too far from the
 * broker's live tick. config.risk.maxSlippagePips is fixed to 10 for the
 * whole test run via vitest.config.ts's `test.env`, same fixture pattern
 * gridRiskGuard.test.ts uses for maxGridRiskPercent.
 */
describe("checkSlippage", () => {
  it("uses a maxSlippagePips of 10 for this test run (sanity check on the fixture)", () => {
    expect(config.risk.maxSlippagePips).toBe(10);
  });

  it("allows an order whose price matches the current mid exactly", () => {
    const result = checkSlippage({ submittedPrice: 1.1, currentBid: 1.0999, currentAsk: 1.1001, pipSize: 0.0001 });
    expect(result).toEqual({ allowed: true });
  });

  it("allows an order within the pip threshold", () => {
    // Mid is 1.1, submitted 1.1005 -> 5 pips of drift, under the 10 pip cap.
    const result = checkSlippage({ submittedPrice: 1.1005, currentBid: 1.0999, currentAsk: 1.1001, pipSize: 0.0001 });
    expect(result.allowed).toBe(true);
  });

  it("allows an order exactly at the pip threshold boundary", () => {
    // Mid is 1.1, submitted 1.101 -> exactly 10 pips.
    const result = checkSlippage({ submittedPrice: 1.101, currentBid: 1.0999, currentAsk: 1.1001, pipSize: 0.0001 });
    expect(result.allowed).toBe(true);
  });

  it("rejects an order a hair past the pip threshold", () => {
    const result = checkSlippage({ submittedPrice: 1.1011, currentBid: 1.0999, currentAsk: 1.1001, pipSize: 0.0001 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toMatch(/exceeding the maximum allowed 10 pips/);
  });

  it("rejects a grossly stale price the same as an adverse market spike would look", () => {
    const result = checkSlippage({ submittedPrice: 1.05, currentBid: 1.0999, currentAsk: 1.1001, pipSize: 0.0001 });
    expect(result.allowed).toBe(false);
    expect(result.reason).toContain("pips");
  });

  it("fails open when no submitted price was sent (an older app build, or the client didn't attach one)", () => {
    const result = checkSlippage({ currentBid: 1.0999, currentAsk: 1.1001, pipSize: 0.0001 });
    expect(result.allowed).toBe(true);
  });

  it("fails open when there is no live tick cached yet for this account/symbol", () => {
    const result = checkSlippage({ submittedPrice: 1.1, pipSize: 0.0001 });
    expect(result.allowed).toBe(true);
  });

  it("fails open when the symbol's pip size is unknown", () => {
    const result = checkSlippage({ submittedPrice: 1.1, currentBid: 1.0999, currentAsk: 1.1001 });
    expect(result.allowed).toBe(true);
  });

  it("fails open on a zero/invalid pip size rather than dividing by zero", () => {
    const result = checkSlippage({ submittedPrice: 1.1, currentBid: 1.0999, currentAsk: 1.1001, pipSize: 0 });
    expect(result.allowed).toBe(true);
  });
});

describe("pipSizeFromDigits", () => {
  it("mirrors BridgeEA.mq5's PipSize(): 5-digit majors use 10x point", () => {
    expect(pipSizeFromDigits(0.00001, 5)).toBeCloseTo(0.0001, 8);
  });

  it("mirrors BridgeEA.mq5's PipSize(): 3-digit JPY pairs use 10x point", () => {
    expect(pipSizeFromDigits(0.001, 3)).toBeCloseTo(0.01, 6);
  });

  it("mirrors BridgeEA.mq5's PipSize(): 4-digit/2-digit symbols use point directly", () => {
    expect(pipSizeFromDigits(0.0001, 4)).toBeCloseTo(0.0001, 8);
    expect(pipSizeFromDigits(0.01, 2)).toBeCloseTo(0.01, 6);
  });

  it("does not charge half the spread as drift: a BUY at the ask passes on a very wide spread (BTC)", () => {
    // 640-pip spread, order at the ask -> 320 pips from mid but 0 from the ask.
    const result = checkSlippage({ side: "BUY", submittedPrice: 100.032, currentBid: 99.968, currentAsk: 100.032, pipSize: 0.0001 * 1 });
    expect(result).toEqual({ allowed: true });
  });

  it("a SELL is compared with the bid", () => {
    expect(checkSlippage({ side: "SELL", submittedPrice: 99.968, currentBid: 99.968, currentAsk: 100.032, pipSize: 0.0001 }).allowed).toBe(true);
  });

  it("still rejects real drift past both the cap and the spread", () => {
    const result = checkSlippage({ side: "BUY", submittedPrice: 100.5, currentBid: 99.968, currentAsk: 100.032, pipSize: 0.0001 });
    expect(result.allowed).toBe(false);
  });
});
