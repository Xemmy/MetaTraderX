import { describe, expect, it } from "vitest";
import { computeSymbolExposure, type ExposurePosition, type SymbolExposureMeta } from "../src/analysis/symbolExposure";

function meta(overrides: Partial<SymbolExposureMeta> = {}): SymbolExposureMeta {
  return { tickValue: 1, tickSize: 0.0001, ...overrides };
}

describe("computeSymbolExposure", () => {
  it("sums open lots and USD risk per symbol", () => {
    const positions: ExposurePosition[] = [
      { symbol: "EURUSD", volume: 0.2, openPrice: 1.085, sl: 1.084 },
      { symbol: "EURUSD", volume: 0.1, openPrice: 1.086, sl: 1.084 },
      { symbol: "GBPUSD", volume: 0.05, openPrice: 1.27, sl: 1.268 },
    ];
    const metaBySymbol = new Map([
      ["EURUSD", meta()],
      ["GBPUSD", meta({ tickValue: 0.85 })],
    ]);

    const result = computeSymbolExposure(positions, metaBySymbol);

    expect(result).toEqual([
      // distance/tickSize*tickValue*volume: (0.001/0.0001)*1*0.2=2, (0.002/0.0001)*1*0.1=2
      { symbol: "EURUSD", openLots: 0.3, pendingLots: 0, activeRiskUsd: 4 },
      { symbol: "GBPUSD", openLots: 0.05, pendingLots: 0, activeRiskUsd: Math.round(20 * 0.85 * 0.05 * 100) / 100 },
    ]);
  });

  it("still counts open lots for a position with no stop-loss, contributing zero risk", () => {
    const result = computeSymbolExposure([{ symbol: "XAUUSD", volume: 0.5 }], new Map());
    expect(result).toEqual([{ symbol: "XAUUSD", openLots: 0.5, pendingLots: 0, activeRiskUsd: 0 }]);
  });

  it("contributes zero risk when the symbol's tick meta is unknown", () => {
    const result = computeSymbolExposure(
      [{ symbol: "USDJPY", volume: 0.1, openPrice: 150, sl: 149 }],
      new Map()
    );
    expect(result).toEqual([{ symbol: "USDJPY", openLots: 0.1, pendingLots: 0, activeRiskUsd: 0 }]);
  });

  it("ignores positions with no symbol or non-positive volume", () => {
    const result = computeSymbolExposure(
      [
        { symbol: "", volume: 1 },
        { symbol: "EURUSD", volume: 0 },
        { symbol: "EURUSD", volume: -0.1 },
      ],
      new Map()
    );
    expect(result).toEqual([]);
  });

  it("sorts entries alphabetically by symbol", () => {
    const result = computeSymbolExposure(
      [
        { symbol: "XAUUSD", volume: 0.1 },
        { symbol: "EURUSD", volume: 0.1 },
        { symbol: "GBPUSD", volume: 0.1 },
      ],
      new Map()
    );
    expect(result.map((e) => e.symbol)).toEqual(["EURUSD", "GBPUSD", "XAUUSD"]);
  });
});
