import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";

const validRule = {
  id: "1700000000000000",
  symbol: "XAUUSD",
  kind: "priceCross",
  direction: "up",
  threshold: 2400,
  enabled: true,
  oneShot: false,
  cooldownSeconds: 300,
};

describe("SYNC_ALERT_RULES envelope acceptance", () => {
  it("accepts the type on the signed envelope", () => {
    const envelope = {
      type: "SYNC_ALERT_RULES",
      timestamp: 1_700_000_000_000,
      nonce: "abcdefgh1234",
      signature: "a".repeat(64),
      payload: { rules: [] },
    };
    expect(validateEnvelopeShape(envelope).valid).toBe(true);
  });

  // Stored and evaluated by the bridge itself (alerts/alertRuleStore.ts);
  // the EA has no concept of alert rules.
  it("is not in relay.ts's forwardedToEa list", () => {
    expect(forwardedToEa).not.toContain("SYNC_ALERT_RULES");
  });
});

describe("SYNC_ALERT_RULES payload schema", () => {
  const check = (rules: unknown[]) => validatePayloadForType("SYNC_ALERT_RULES", { rules }).valid;

  it("accepts an empty set (the trader deleted every rule)", () => {
    expect(check([])).toBe(true);
  });

  it("accepts each kind, with optional anchorPrice and lastFiredAt", () => {
    expect(check([validRule])).toBe(true);
    expect(check([{ ...validRule, kind: "percentMove", anchorPrice: 2390.5, lastFiredAt: 1_700_000_000_000 }])).toBe(true);
    expect(check([{ ...validRule, kind: "trendFlip" }])).toBe(true);
    expect(check([{ ...validRule, kind: "pnlThreshold", direction: "down", threshold: -250 }])).toBe(true);
  });

  it("rejects an unknown kind or direction", () => {
    expect(check([{ ...validRule, kind: "volumeSpike" }])).toBe(false);
    expect(check([{ ...validRule, direction: "sideways" }])).toBe(false);
  });

  it("rejects evaluation state the bridge owns", () => {
    expect(check([{ ...validRule, conditionMet: true }])).toBe(false);
  });

  it("rejects a non-positive anchor and a negative or fractional cooldown", () => {
    expect(check([{ ...validRule, anchorPrice: 0 }])).toBe(false);
    expect(check([{ ...validRule, cooldownSeconds: -1 }])).toBe(false);
    expect(check([{ ...validRule, cooldownSeconds: 1.5 }])).toBe(false);
  });

  it("rejects more than 100 rules (a usability ceiling, not a safety one)", () => {
    expect(check(Array.from({ length: 100 }, (_, i) => ({ ...validRule, id: `r${i}` })))).toBe(true);
    expect(check(Array.from({ length: 101 }, (_, i) => ({ ...validRule, id: `r${i}` })))).toBe(false);
  });

  it("requires the rules field", () => {
    expect(validatePayloadForType("SYNC_ALERT_RULES", {}).valid).toBe(false);
  });
});
