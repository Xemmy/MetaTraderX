import { describe, expect, it } from "vitest";
import { summarizeTradeHistory } from "../src/assistant/historySummary";
import type { TradeHistoryEntryPayload } from "../src/schemas/types";

const DAY = 24 * 60 * 60 * 1000;
const T0 = Date.UTC(2026, 9, 20, 12, 0, 0);

function close(symbol: string, net: number, timestamp = T0, extra: Partial<TradeHistoryEntryPayload> = {}): TradeHistoryEntryPayload {
  return {
    accountId: "1",
    ticket: Math.floor(Math.random() * 1e6),
    orderId: "o",
    symbol,
    status: "CLOSED",
    volume: 0.1,
    profit: net,
    commission: 0,
    swap: 0,
    netRealizedPnl: net,
    timestamp,
    ...extra,
  };
}

describe("summarizeTradeHistory", () => {
  it("returns zeroed, null-rate output for an empty journal", () => {
    const s = summarizeTradeHistory([]);
    expect(s.closes).toBe(0);
    expect(s.winRatePercent).toBeNull();
    expect(s.profitFactor).toBeNull();
    expect(s.from).toBeNull();
    expect(s.bySymbol).toEqual([]);
  });

  it("counts only CLOSED entries with a numeric netRealizedPnl", () => {
    const s = summarizeTradeHistory([
      close("XAUUSD", 10),
      close("XAUUSD", 0, T0, { status: "FILLED", netRealizedPnl: undefined }),
      close("XAUUSD", 5, T0, { netRealizedPnl: undefined }),
    ]);
    expect(s.closes).toBe(1);
  });

  it("computes win rate, profit factor, averages and net from the closes", () => {
    const s = summarizeTradeHistory([close("A", 30), close("A", 10), close("A", -20), close("A", 0)]);
    expect(s).toMatchObject({
      closes: 4,
      wins: 2,
      losses: 1,
      breakeven: 1,
      winRatePercent: 50,
      netPnl: 20,
      grossProfit: 40,
      grossLoss: 20,
      profitFactor: 2,
      avgWin: 20,
      avgLoss: 20,
    });
  });

  it("ranks symbols by absolute net P&L and flags the worst/best closes", () => {
    const s = summarizeTradeHistory([close("EURUSD", -100), close("EURUSD", -50), close("XAUUSD", 40), close("XAUUSD", 60)]);
    expect(s.bySymbol.map((x) => x.symbol)).toEqual(["EURUSD", "XAUUSD"]);
    expect(s.bySymbol[0]).toMatchObject({ netPnl: -150, closes: 2, winRatePercent: 0 });
    expect(s.worstCloses[0].netPnl).toBe(-100);
    expect(s.bestCloses[0].netPnl).toBe(60);
  });

  it("groups by UTC day, newest first", () => {
    const s = summarizeTradeHistory([close("A", 5, T0), close("A", -2, T0), close("A", 7, T0 - DAY)]);
    expect(s.byDay).toEqual([
      { day: "2026-10-20", closes: 2, netPnl: 3 },
      { day: "2026-10-19", closes: 1, netPnl: 7 },
    ]);
  });

  it("surfaces UNKNOWN-symbol closes instead of hiding them", () => {
    const s = summarizeTradeHistory([close("UNKNOWN", -5), close("XAUUSD", 5)]);
    expect(s.unknownSymbolCloses).toBe(1);
    expect(s.closes).toBe(2);
  });

  it("totals fees across closes", () => {
    const s = summarizeTradeHistory([close("A", 10, T0, { commission: -1.5, swap: -0.25 }), close("A", 10, T0, { commission: -1.5 })]);
    expect(s.totalCommission).toBe(-3);
    expect(s.totalSwap).toBe(-0.25);
  });
});
