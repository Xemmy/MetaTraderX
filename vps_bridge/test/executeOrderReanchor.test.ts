import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";

/**
 * EXECUTE_ORDER.reanchorStops: set only on a copy-trade leg bound for a
 * different broker than the one the stops were priced on.
 */
describe("EXECUTE_ORDER reanchorStops schema", () => {
  const base = { orderId: "o1", symbol: "XAUUSD", side: "BUY", volume: 0.1, stopLoss: 2300 };

  it("accepts a copy leg that re-anchors its stops against a source price", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", { ...base, price: 2310, reanchorStops: true }).valid).toBe(true);
  });

  it("still accepts an order without it (every order that is not a cross-broker copy)", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", base).valid).toBe(true);
  });

  it("rejects a non-boolean value", () => {
    expect(validatePayloadForType("EXECUTE_ORDER", { ...base, reanchorStops: "yes" }).valid).toBe(false);
  });
});
