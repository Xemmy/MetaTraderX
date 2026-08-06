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

  it("counts hand-opened positions too -- exposure is about the account, not the EA", () => {
    // Deliberately unlike BASKET_STATUS's totalFloatingPnl, which stays
    // EA-owned-only because the drawdown guard blocks new orders off it.
    // Nothing blocks on exposure, and half a lot of gold is half a lot of
    // gold whoever opened it -- leaving hand-opened volume out under-reported
    // exactly the thing this engine exists to show.
    //
    // Note the honest asymmetry this produces: a hand-opened position
    // usually carries no stop, so it adds to openLots while adding nothing
    // to activeRiskUsd. Unbounded risk genuinely cannot be a dollar figure.
    const result = computeSymbolExposure(
      [
        { symbol: "XAUUSD", volume: 0.1, openPrice: 4000, sl: 3990 }, // EA-owned, protected
        { symbol: "XAUUSD", volume: 0.5 }, // hand-opened, no stop
      ],
      new Map([["XAUUSD", meta({ tickValue: 1, tickSize: 0.01 })]]),
    );

    expect(result).toHaveLength(1);
    expect(result[0].openLots).toBeCloseTo(0.6, 9);
    // Only the protected leg contributes dollars: (10/0.01)*1*0.1 = 100.
    expect(result[0].activeRiskUsd).toBeCloseTo(100, 9);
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

  describe("pending orders", () => {
    it("reports pendingLots: 0 when the argument is omitted entirely", () => {
      // The call shape every pre-existing caller uses, and what an EA build
      // older than BASKET_STATUS's `pendingOrders` field still produces.
      const result = computeSymbolExposure([{ symbol: "EURUSD", volume: 0.2 }], new Map());
      expect(result).toEqual([{ symbol: "EURUSD", openLots: 0.2, pendingLots: 0, activeRiskUsd: 0 }]);
    });

    it("sums resting volume into pendingLots", () => {
      const result = computeSymbolExposure(
        [{ symbol: "EURUSD", volume: 0.2 }],
        new Map(),
        [
          { symbol: "EURUSD", volume: 0.1 },
          { symbol: "EURUSD", volume: 0.05 },
        ]
      );
      expect(result).toEqual([{ symbol: "EURUSD", openLots: 0.2, pendingLots: 0.15, activeRiskUsd: 0 }]);
    });

    it("counts a priced, stopped resting order toward activeRiskUsd", () => {
      // A grid's resting legs share the ladder's outer stop, so the dollars
      // at stake if they fill belong in the same total the open legs are in.
      // 10 pips (0.0010 / 0.0001 = 10 ticks) * 1 tickValue * 0.1 lots = 1.
      const result = computeSymbolExposure(
        [],
        new Map([["EURUSD", meta()]]),
        [{ symbol: "EURUSD", volume: 0.1, price: 1.085, sl: 1.084 }]
      );
      expect(result).toEqual([{ symbol: "EURUSD", openLots: 0, pendingLots: 0.1, activeRiskUsd: 1 }]);
    });

    it("adds open and pending risk on the same symbol into one figure", () => {
      const result = computeSymbolExposure(
        [{ symbol: "EURUSD", volume: 0.1, openPrice: 1.086, sl: 1.084 }],
        new Map([["EURUSD", meta()]]),
        [{ symbol: "EURUSD", volume: 0.1, price: 1.085, sl: 1.084 }]
      );
      // 20 ticks * 0.1 = 2 open, plus 10 ticks * 0.1 = 1 pending.
      expect(result).toEqual([{ symbol: "EURUSD", openLots: 0.1, pendingLots: 0.1, activeRiskUsd: 3 }]);
    });

    it("still counts pendingLots for an order with no stop, contributing zero risk", () => {
      const result = computeSymbolExposure([], new Map([["EURUSD", meta()]]), [
        { symbol: "EURUSD", volume: 0.1, price: 1.085 },
      ]);
      expect(result).toEqual([{ symbol: "EURUSD", openLots: 0, pendingLots: 0.1, activeRiskUsd: 0 }]);
    });

    it("creates an entry for a symbol that has resting orders but nothing open", () => {
      // The fully-unfilled grid case -- previously invisible, since
      // BASKET_STATUS was suppressed entirely when no position matched.
      const result = computeSymbolExposure([], new Map(), [{ symbol: "XAUUSD", volume: 0.3 }]);
      expect(result).toEqual([{ symbol: "XAUUSD", openLots: 0, pendingLots: 0.3, activeRiskUsd: 0 }]);
    });

    it("ignores resting orders with no symbol or non-positive volume", () => {
      const result = computeSymbolExposure([], new Map(), [
        { symbol: "", volume: 1 },
        { symbol: "EURUSD", volume: 0 },
        { symbol: "EURUSD", volume: -0.1 },
      ]);
      expect(result).toEqual([]);
    });
  });
});
