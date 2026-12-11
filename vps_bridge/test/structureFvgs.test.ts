import { describe, expect, it } from "vitest";
import { MAX_RELAYED_FVGS, narrowFvgFields } from "../src/analysis/structureFvgs";
import type { MtfFvg } from "../src/schemas/types";

function fvg(overrides: Partial<Record<keyof MtfFvg, unknown>> = {}): Record<string, unknown> {
  return {
    timeframe: "H1",
    direction: "BULLISH",
    top: 4126.4,
    bottom: 4121.9,
    side: "BELOW",
    distancePips: 41.1,
    sizePips: 45,
    filledPercent: 12.5,
    ageBars: 7,
    near: false,
    ...overrides,
  };
}

describe("narrowFvgFields", () => {
  // An EA build before 4.50, or one with InpMtfFvgEnabled off, sends none of
  // the three fields. A stray list without fvgTimeframes must not read as
  // "scanned, nothing open".
  it("drops every gap field when fvgTimeframes is missing", () => {
    expect(narrowFvgFields({})).toEqual({});
    expect(narrowFvgFields({ fvgs: [fvg()], fvgLookbackBars: 200 })).toEqual({});
    expect(narrowFvgFields({ fvgTimeframes: "H1", fvgs: [fvg()] })).toEqual({});
  });

  it("passes a well-formed reading through unchanged", () => {
    const gaps = [
      fvg({ timeframe: "M5", direction: "BEARISH", side: "ABOVE", top: 4133, bottom: 4131.2, near: true }),
      fvg(),
    ];
    expect(narrowFvgFields({ fvgLookbackBars: 200, fvgTimeframes: ["M5", "H1"], fvgs: gaps })).toEqual({
      fvgLookbackBars: 200,
      fvgTimeframes: ["M5", "H1"],
      fvgs: gaps,
    });
  });

  it("keeps an empty scan as an empty list, distinct from no gap data at all", () => {
    expect(narrowFvgFields({ fvgTimeframes: [], fvgs: [] })).toEqual({ fvgTimeframes: [], fvgs: [] });
    expect(narrowFvgFields({ fvgTimeframes: ["H4"] })).toEqual({ fvgTimeframes: ["H4"], fvgs: [] });
  });

  // MN1 is not on the EA's allow-list, so a frame naming it is not from a
  // build this bridge knows.
  it("filters timeframes off the allow-list and duplicates", () => {
    const narrowed = narrowFvgFields({ fvgTimeframes: ["M5", "MN1", "m15", 15, "M5", "W1"], fvgs: [] });
    expect(narrowed.fvgTimeframes).toEqual(["M5", "W1"]);
  });

  it("drops a gap on a timeframe the same frame says it did not scan", () => {
    const narrowed = narrowFvgFields({
      fvgTimeframes: ["H1"],
      fvgs: [fvg({ timeframe: "H4" }), fvg({ timeframe: "MN1" }), fvg()],
    });
    expect(narrowed.fvgs).toEqual([fvg()]);
  });

  it("filters unusable gaps one by one rather than rejecting the list", () => {
    const narrowed = narrowFvgFields({
      fvgTimeframes: ["H1"],
      fvgs: [
        null,
        "gap",
        fvg({ direction: "BUY" }),
        fvg({ side: "SELL" }),
        fvg({ top: "4126.4" }),
        fvg({ bottom: Number.NaN }),
        fvg({ top: 4120, bottom: 4121.9 }),
        fvg({ bottom: 0 }),
        fvg({ distancePips: -1 }),
        fvg({ sizePips: Number.POSITIVE_INFINITY }),
        fvg({ filledPercent: 100.5 }),
        fvg({ filledPercent: -0.1 }),
        fvg({ ageBars: -2 }),
        fvg(),
      ],
    });
    expect(narrowed.fvgs).toEqual([fvg()]);
  });

  it("accepts a zero-height remainder edge and an AT gap at distance 0", () => {
    const at = fvg({ side: "AT", distancePips: 0, top: 4130, bottom: 4130, sizePips: 0, filledPercent: 99.9 });
    expect(narrowFvgFields({ fvgTimeframes: ["H1"], fvgs: [at] }).fvgs).toEqual([at]);
  });

  it("reads near as false unless it is literally true", () => {
    const narrowed = narrowFvgFields({ fvgTimeframes: ["H1"], fvgs: [fvg({ near: "true" }), fvg({ near: 1 })] });
    expect(narrowed.fvgs?.map((g) => g.near)).toEqual([false, false]);
  });

  it("drops fvgLookbackBars unless it is a positive integer", () => {
    for (const bad of [0, -5, 12.5, "200", Number.NaN]) {
      expect(narrowFvgFields({ fvgTimeframes: ["H1"], fvgLookbackBars: bad })).not.toHaveProperty("fvgLookbackBars");
    }
  });

  // Bounds what a runaway EA build can push into the connect-time replay
  // burst; the EA itself never sends more than 18.
  it("clamps the list to MAX_RELAYED_FVGS", () => {
    const many = Array.from({ length: MAX_RELAYED_FVGS + 10 }, (_, i) => fvg({ ageBars: i + 2 }));
    const narrowed = narrowFvgFields({ fvgTimeframes: ["H1"], fvgs: many });
    expect(narrowed.fvgs).toHaveLength(MAX_RELAYED_FVGS);
    expect(narrowed.fvgs?.[0].ageBars).toBe(2);
  });

  it("strips fields a gap does not define", () => {
    const narrowed = narrowFvgFields({ fvgTimeframes: ["H1"], fvgs: [{ ...fvg(), ticket: 123 }] });
    expect(narrowed.fvgs?.[0]).not.toHaveProperty("ticket");
  });
});
