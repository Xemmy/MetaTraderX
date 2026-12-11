import { describe, expect, it } from "vitest";
import { buildStructureSnapshot } from "../src/analysis/structureSnapshot";
import { config } from "../src/config";
import type { MtfFvg, MtfPoi, MtfStructurePayload } from "../src/schemas/types";

const NOW = 1_700_000_000_000;

function poi(overrides: Partial<MtfPoi> = {}): MtfPoi {
  return {
    kind: "MID_RANGE_EQUILIBRIUM",
    timeframe: "H4",
    price: 4100,
    side: "ABOVE",
    distancePips: 12.5,
    near: true,
    ...overrides,
  };
}

function structure(overrides: Partial<MtfStructurePayload> = {}): MtfStructurePayload {
  return {
    symbol: "XAUUSD",
    preset: "SWING",
    macroTf: "D1",
    swingTf: "H4",
    entryTf: "M15",
    onDemand: false,
    macroBias: "RANGE_COMPRESSION",
    swingBias: "CONSOLIDATION",
    entryBias: "SWEEP_REVERT",
    macroHigh: 4200,
    macroLow: 4000,
    macroRangePips: 2000,
    macroAtr: 42,
    swingHigh: 4185,
    swingLow: 4025,
    swingRangePips: 1600,
    swingAtr: 18,
    asianValid: true,
    asianComplete: true,
    asianHigh: 4142,
    asianLow: 4118,
    asianRangePips: 240,
    asianBars: 28,
    asianStartHourGmt: 0,
    asianEndHourGmt: 7,
    serverGmtOffsetMinutes: 120,
    midPrice: 4130,
    poiCount: 1,
    pois: [poi()],
    timestamp: NOW,
    ...overrides,
  };
}

describe("buildStructureSnapshot", () => {
  // Guards the fixtures below: if the configured window ever drops under the
  // ages these tests use, the staleness assertions would start passing for
  // the wrong reason.
  it("runs against a staleness window the fixtures can straddle", () => {
    expect(config.analysis.structureStaleAfterMs).toBeGreaterThan(60_000);
  });

  it("reports unavailable when the EA has never broadcast", () => {
    const snapshot = buildStructureSnapshot({ requestedSymbol: "XAUUSD", nowMs: NOW });

    expect(snapshot.available).toBe(false);
    expect(snapshot.pois).toEqual([]);
    expect(snapshot.macroBias).toBe("UNKNOWN");
    expect(snapshot.swingBias).toBe("UNKNOWN");
    expect(snapshot.entryBias).toBe("UNKNOWN");
    expect(snapshot.macroHigh).toBeNull();
    expect(snapshot.asOfMs).toBeNull();
    expect(snapshot.stale).toBe(false);
    expect(snapshot.message).toMatch(/waiting for the first structural reading/i);
  });

  // The EA reports only on its attached chart symbol, so answering with
  // another instrument's corridor would be actively misleading.
  it("reports unavailable and names the EA's actual symbol on a mismatch", () => {
    const snapshot = buildStructureSnapshot({
      requestedSymbol: "EURUSD",
      structure: structure({ symbol: "XAUUSD" }),
      nowMs: NOW,
    });

    expect(snapshot.available).toBe(false);
    expect(snapshot.pois).toEqual([]);
    expect(snapshot.macroHigh).toBeNull();
    expect(snapshot.message).toContain("XAUUSD");
    expect(snapshot.message).toContain("EURUSD");
  });

  it("matches symbols case-insensitively", () => {
    const snapshot = buildStructureSnapshot({
      requestedSymbol: "xauusd",
      structure: structure(),
      nowMs: NOW,
    });

    expect(snapshot.available).toBe(true);
  });

  it("passes the biases, levels and POIs through unchanged", () => {
    const snapshot = buildStructureSnapshot({
      requestedSymbol: "XAUUSD",
      structure: structure(),
      nowMs: NOW,
    });

    expect(snapshot.available).toBe(true);
    expect(snapshot.preset).toBe("SWING");
    expect(snapshot.macroTf).toBe("D1");
    expect(snapshot.swingTf).toBe("H4");
    expect(snapshot.entryTf).toBe("M15");
    expect(snapshot.macroBias).toBe("RANGE_COMPRESSION");
    expect(snapshot.swingBias).toBe("CONSOLIDATION");
    expect(snapshot.entryBias).toBe("SWEEP_REVERT");
    expect(snapshot.macroHigh).toBe(4200);
    expect(snapshot.swingLow).toBe(4025);
    expect(snapshot.serverGmtOffsetMinutes).toBe(120);
    expect(snapshot.pois).toHaveLength(1);
    expect(snapshot.pois[0].kind).toBe("MID_RANGE_EQUILIBRIUM");
    expect(snapshot.asOfMs).toBe(NOW);
    expect(snapshot.ageMs).toBe(0);
    expect(snapshot.stale).toBe(false);
  });

  // The real-data rule: a window the EA could not measure must not surface
  // as a set of numbers that look measured.
  it("nulls the session levels when the Asian window was not valid", () => {
    const snapshot = buildStructureSnapshot({
      requestedSymbol: "XAUUSD",
      structure: structure({ asianValid: false, entryBias: "UNKNOWN" }),
      nowMs: NOW,
    });

    expect(snapshot.available).toBe(true);
    expect(snapshot.asianValid).toBe(false);
    expect(snapshot.asianHigh).toBeNull();
    expect(snapshot.asianLow).toBeNull();
    expect(snapshot.asianRangePips).toBeNull();
    expect(snapshot.message).toMatch(/no usable asian session/i);
  });

  it("is not stale exactly at the configured threshold", () => {
    const snapshot = buildStructureSnapshot({
      requestedSymbol: "XAUUSD",
      structure: structure(),
      nowMs: NOW + config.analysis.structureStaleAfterMs,
    });

    expect(snapshot.ageMs).toBe(config.analysis.structureStaleAfterMs);
    expect(snapshot.stale).toBe(false);
  });

  it("is stale one millisecond past the threshold, and says so", () => {
    const snapshot = buildStructureSnapshot({
      requestedSymbol: "XAUUSD",
      structure: structure(),
      nowMs: NOW + config.analysis.structureStaleAfterMs + 1,
    });

    expect(snapshot.stale).toBe(true);
    expect(snapshot.message).toMatch(/old/i);
  });

  it("clamps a negative age rather than reporting a reading from the future", () => {
    const snapshot = buildStructureSnapshot({
      requestedSymbol: "XAUUSD",
      structure: structure(),
      nowMs: NOW - 60_000,
    });

    expect(snapshot.ageMs).toBe(0);
    expect(snapshot.stale).toBe(false);
  });

  it("counts only the POIs the EA flagged near", () => {
    const snapshot = buildStructureSnapshot({
      requestedSymbol: "XAUUSD",
      structure: structure({
        pois: [poi({ near: true }), poi({ kind: "HTF_SUPPORT_DEMAND", near: false }), poi({ kind: "HTF_RESISTANCE_SUPPLY", near: true })],
      }),
      nowMs: NOW,
    });

    expect(snapshot.message).toContain("2 points of interest");
  });

  it("does not throw when the POI list is missing entirely", () => {
    const broken = { ...structure(), pois: undefined } as unknown as MtfStructurePayload;
    const snapshot = buildStructureSnapshot({ requestedSymbol: "XAUUSD", structure: broken, nowMs: NOW });

    expect(snapshot.available).toBe(true);
    expect(snapshot.pois).toEqual([]);
  });

  describe("Indicator Confluence Layer", () => {
    it("passes the confluence fields through unchanged when the EA reports them", () => {
      const snapshot = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure({
          vwap: 4128,
          vwapUpperBand1: 4136,
          vwapLowerBand1: 4120,
          vwapUpperBand2: 4144,
          vwapLowerBand2: 4112,
          ema9: 4131,
          ema21: 4125,
          trendStatus: "BULLISH_CROSSOVER",
          entryAtr: 6.4,
          stochK: 72.5,
          stochD: 68.1,
          stochZone: "NEUTRAL",
          directionalBias: "BULLISH",
          confidence: "MEDIUM",
          entryZoneLow: 4126.4,
          entryZoneHigh: 4130,
          stopLoss: 4120.4,
          takeProfit1: 4149.2,
          takeProfit2: 4168.4,
          invalidationNote: "Invalidated on a close back below VWAP (4128.00) or the 9 EMA crossing back below the 21 EMA.",
        }),
        nowMs: NOW,
      });

      expect(snapshot.vwap).toBe(4128);
      expect(snapshot.vwapUpperBand1).toBe(4136);
      expect(snapshot.ema9).toBe(4131);
      expect(snapshot.ema21).toBe(4125);
      expect(snapshot.trendStatus).toBe("BULLISH_CROSSOVER");
      expect(snapshot.entryAtr).toBe(6.4);
      expect(snapshot.stochK).toBe(72.5);
      expect(snapshot.stochZone).toBe("NEUTRAL");
      expect(snapshot.directionalBias).toBe("BULLISH");
      expect(snapshot.confidence).toBe("MEDIUM");
      expect(snapshot.stopLoss).toBe(4120.4);
      expect(snapshot.takeProfit1).toBe(4149.2);
      expect(snapshot.takeProfit2).toBe(4168.4);
      expect(snapshot.invalidationNote).toContain("VWAP");
      expect(snapshot.message).toMatch(/bullish confluence \(medium confidence\)/i);
    });

    // The real-data rule again: a reading from an EA build that predates
    // this layer must surface as "no reading", never as zeros that look
    // like a real (and, worse, NEUTRAL/flat) confluence read.
    it("nulls the confluence layer when the cached reading predates it", () => {
      const snapshot = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure(),
        nowMs: NOW,
      });

      expect(snapshot.available).toBe(true);
      expect(snapshot.vwap).toBeNull();
      expect(snapshot.entryAtr).toBeNull();
      expect(snapshot.stochK).toBeNull();
      expect(snapshot.stopLoss).toBeNull();
      expect(snapshot.trendStatus).toBe("UNKNOWN");
      expect(snapshot.stochZone).toBe("UNKNOWN");
      expect(snapshot.directionalBias).toBe("UNKNOWN");
      expect(snapshot.confidence).toBeNull();
      expect(snapshot.invalidationNote).toBeNull();
      // No clause about a bias the reading never reported.
      expect(snapshot.message).not.toMatch(/confluence/i);
    });

    it("narrates a bearish bias without a confidence label when confidence is missing", () => {
      const snapshot = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure({ directionalBias: "BEARISH", confidence: undefined }),
        nowMs: NOW,
      });

      expect(snapshot.message).toMatch(/bearish confluence on the entry tf/i);
      expect(snapshot.message).not.toContain("confidence)");
    });

    it("narrates NEUTRAL as no confluence setup, distinct from no reading at all", () => {
      const snapshot = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure({ directionalBias: "NEUTRAL" }),
        nowMs: NOW,
      });

      expect(snapshot.message).toMatch(/no confluence setup right now/i);
    });
  });

  describe("fair value gaps", () => {
    function gap(overrides: Partial<MtfFvg> = {}): MtfFvg {
      return {
        timeframe: "H1",
        direction: "BULLISH",
        top: 4126.4,
        bottom: 4121.9,
        side: "BELOW",
        distancePips: 36,
        sizePips: 45,
        filledPercent: 0,
        ageBars: 9,
        near: false,
        ...overrides,
      };
    }

    it("passes the gap fields through unchanged when the EA reports them", () => {
      const gaps = [gap({ timeframe: "M5", direction: "BEARISH", side: "ABOVE", near: true }), gap()];
      const snapshot = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure({ fvgLookbackBars: 200, fvgTimeframes: ["M5", "H1"], fvgs: gaps }),
        nowMs: NOW,
      });

      expect(snapshot.fvgLookbackBars).toBe(200);
      expect(snapshot.fvgTimeframes).toEqual(["M5", "H1"]);
      expect(snapshot.fvgs).toEqual(gaps);
      expect(snapshot.message).toMatch(/1 unfilled fair value gap within the watch band/i);
    });

    // Absent and empty are different answers: an EA build before 4.50 says
    // nothing about gaps, while an empty scan says there are none open.
    it("nulls the gap fields when the cached reading predates them", () => {
      const snapshot = buildStructureSnapshot({ requestedSymbol: "XAUUSD", structure: structure(), nowMs: NOW });

      expect(snapshot.fvgLookbackBars).toBeNull();
      expect(snapshot.fvgTimeframes).toBeNull();
      expect(snapshot.fvgs).toEqual([]);
      expect(snapshot.message).not.toMatch(/fair value gap/i);
    });

    it("keeps an empty scan as an empty list with its timeframes", () => {
      const snapshot = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure({ fvgLookbackBars: 200, fvgTimeframes: ["H1", "H4"], fvgs: [] }),
        nowMs: NOW,
      });

      expect(snapshot.fvgTimeframes).toEqual(["H1", "H4"]);
      expect(snapshot.fvgs).toEqual([]);
    });

    it("does not show gaps without the list of timeframes they were scanned on", () => {
      const snapshot = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure({ fvgs: [gap({ near: true })] }),
        nowMs: NOW,
      });

      expect(snapshot.fvgs).toEqual([]);
      expect(snapshot.message).not.toMatch(/fair value gap/i);
    });

    it("pluralizes the watch-band count and skips it when no gap is near", () => {
      const near = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure({ fvgTimeframes: ["H1"], fvgs: [gap({ near: true }), gap({ near: true, side: "AT" })] }),
        nowMs: NOW,
      });
      expect(near.message).toMatch(/2 unfilled fair value gaps within the watch band/i);

      const far = buildStructureSnapshot({
        requestedSymbol: "XAUUSD",
        structure: structure({ fvgTimeframes: ["H1"], fvgs: [gap()] }),
        nowMs: NOW,
      });
      expect(far.message).not.toMatch(/fair value gap/i);
    });

    it("reports no gaps when the snapshot is unavailable", () => {
      const snapshot = buildStructureSnapshot({
        requestedSymbol: "EURUSD",
        structure: structure({ fvgTimeframes: ["H1"], fvgs: [gap()] }),
        nowMs: NOW,
      });

      expect(snapshot.available).toBe(false);
      expect(snapshot.fvgLookbackBars).toBeNull();
      expect(snapshot.fvgTimeframes).toBeNull();
      expect(snapshot.fvgs).toEqual([]);
    });
  });
});
