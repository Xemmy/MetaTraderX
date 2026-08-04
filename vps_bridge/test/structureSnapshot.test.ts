import { describe, expect, it } from "vitest";
import { buildStructureSnapshot } from "../src/analysis/structureSnapshot";
import { config } from "../src/config";
import type { MtfPoi, MtfStructurePayload } from "../src/schemas/types";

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
});
