import { describe, expect, it } from "vitest";
import { extractLiveMaxDrawdownPercent } from "../src/ws/wsServer";

/**
 * Pulls the EA's own live equity kill-switch ceiling
 * (`killSwitch.effective.maxDrawdownPercent`) out of a cached EA_CONFIG
 * payload, so `sendRegimeSnapshot` can override the bridge's static
 * `config.risk.maxAccountDrawdownPercent` with the number that actually
 * trips the kill-switch. A standalone function rather than a WsServer
 * method, tested directly against plain JSON fixtures without constructing
 * a real WsServer (this codebase never does that in tests -- see
 * tcpBridge.mockMt5.test.ts's fake harness).
 */
describe("extractLiveMaxDrawdownPercent", () => {
  it("reads killSwitch.effective.maxDrawdownPercent from a well-formed EA_CONFIG", () => {
    const eaConfig = {
      rescue: { effective: {}, seed: {}, settable: [], bounds: {} },
      killSwitch: {
        effective: { maxDrawdownPercent: 5, preferHedgeOnTrip: false },
        seed: { maxDrawdownPercent: 20, preferHedgeOnTrip: false },
        settable: ["maxDrawdownPercent", "preferHedgeOnTrip"],
        bounds: { maxDrawdownPercent: { min: 1, max: 25 } },
      },
      activeRescues: 0,
      persisted: false,
      timestamp: 1_700_000_000_000,
    };

    expect(extractLiveMaxDrawdownPercent(eaConfig)).toBe(5);
  });

  it("returns undefined when nothing has been cached for this account yet", () => {
    expect(extractLiveMaxDrawdownPercent(undefined)).toBeUndefined();
  });

  it("returns undefined for an EA build old enough to omit the killSwitch group", () => {
    expect(
      extractLiveMaxDrawdownPercent({
        rescue: { effective: {}, seed: {}, settable: [], bounds: {} },
        activeRescues: 0,
        persisted: false,
        timestamp: 1_700_000_000_000,
      })
    ).toBeUndefined();
  });

  it.each([
    ["killSwitch is a string", { killSwitch: "nope" }],
    ["killSwitch.effective is missing", { killSwitch: {} }],
    ["killSwitch.effective is an array", { killSwitch: { effective: [] } }],
    ["maxDrawdownPercent is a string", { killSwitch: { effective: { maxDrawdownPercent: "5" } } }],
    ["maxDrawdownPercent is missing", { killSwitch: { effective: { preferHedgeOnTrip: true } } }],
    ["maxDrawdownPercent is NaN", { killSwitch: { effective: { maxDrawdownPercent: NaN } } }],
    ["maxDrawdownPercent is Infinity", { killSwitch: { effective: { maxDrawdownPercent: Infinity } } }],
    ["the whole payload is a string", "not-an-object"],
    ["the whole payload is null", null],
    ["the whole payload is a number", 42],
  ])("returns undefined rather than throwing when %s", (_label, malformed) => {
    expect(extractLiveMaxDrawdownPercent(malformed)).toBeUndefined();
  });

  it("accepts a live-adjusted value that differs from the EA's compiled seed", () => {
    // Exactly the trader-reported scenario: killSwitch.seed still carries
    // the compiled 20% default, but a runtime SET_EA_CONFIG dropped
    // .effective to 10% -- the override must track .effective, not .seed.
    expect(
      extractLiveMaxDrawdownPercent({
        killSwitch: {
          effective: { maxDrawdownPercent: 10, preferHedgeOnTrip: false },
          seed: { maxDrawdownPercent: 20, preferHedgeOnTrip: false },
        },
      })
    ).toBe(10);
  });
});
