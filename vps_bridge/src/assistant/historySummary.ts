import type { TradeHistoryEntryPayload } from "../schemas/types";

const TOP_SYMBOLS = 10;
const TOP_DAYS = 14;
const TOP_TRADES = 3;

export interface TradeHistorySummary {
  /** ISO time of the oldest / newest CLOSED entry summarized; null when there are none. */
  from: string | null;
  to: string | null;
  /**
   * Count of CLOSED journal entries. Each is one closing deal, so a position
   * closed in several parts counts once per part -- "closes", not "trades".
   */
  closes: number;
  wins: number;
  losses: number;
  breakeven: number;
  winRatePercent: number | null;
  netPnl: number;
  grossProfit: number;
  /** Positive number: the total of all losing closes. */
  grossLoss: number;
  /** grossProfit / grossLoss; null when there are no losing closes to divide by. */
  profitFactor: number | null;
  avgWin: number | null;
  /** Positive number. */
  avgLoss: number | null;
  totalCommission: number;
  totalSwap: number;
  /** Largest absolute net P&L first, capped. */
  bySymbol: { symbol: string; closes: number; netPnl: number; winRatePercent: number | null }[];
  /** Newest day first (UTC calendar days), capped. */
  byDay: { day: string; closes: number; netPnl: number }[];
  worstCloses: SummaryClose[];
  bestCloses: SummaryClose[];
  /** Closes whose symbol the bridge could not resolve when journaled; they still count above, under "UNKNOWN". */
  unknownSymbolCloses: number;
}

interface SummaryClose {
  symbol: string;
  closedAt: string;
  netPnl: number;
  volume: number | null;
}

/**
 * Pure aggregate over journal entries (persistence/tradeJournal.ts), so the
 * model is handed figures computed in code rather than asked to add up a
 * list -- LLMs are unreliable at arithmetic and CLAUDE.md's no-invented-data
 * rule applies to sums as much as to prices. Only CLOSED entries with a
 * numeric `netRealizedPnl` count: FILLED entries are entries, not outcomes.
 */
export function summarizeTradeHistory(entries: TradeHistoryEntryPayload[]): TradeHistorySummary {
  const closes = entries.filter(
    (e): e is TradeHistoryEntryPayload & { netRealizedPnl: number } =>
      e.status === "CLOSED" && typeof e.netRealizedPnl === "number" && Number.isFinite(e.netRealizedPnl)
  );

  let grossProfit = 0;
  let grossLoss = 0;
  let wins = 0;
  let losses = 0;
  let totalCommission = 0;
  let totalSwap = 0;
  let unknownSymbolCloses = 0;
  const bySymbol = new Map<string, { closes: number; wins: number; netPnl: number }>();
  const byDay = new Map<string, { closes: number; netPnl: number }>();

  for (const close of closes) {
    const pnl = close.netRealizedPnl;
    if (pnl > 0) {
      wins++;
      grossProfit += pnl;
    } else if (pnl < 0) {
      losses++;
      grossLoss += -pnl;
    }
    totalCommission += finiteOr0(close.commission);
    totalSwap += finiteOr0(close.swap);
    if (close.symbol === "UNKNOWN") unknownSymbolCloses++;

    const sym = bySymbol.get(close.symbol) ?? { closes: 0, wins: 0, netPnl: 0 };
    sym.closes++;
    if (pnl > 0) sym.wins++;
    sym.netPnl += pnl;
    bySymbol.set(close.symbol, sym);

    const day = new Date(close.timestamp).toISOString().slice(0, 10);
    const d = byDay.get(day) ?? { closes: 0, netPnl: 0 };
    d.closes++;
    d.netPnl += pnl;
    byDay.set(day, d);
  }

  const byTime = closes.map((c) => c.timestamp);
  const toClose = (c: (typeof closes)[number]): SummaryClose => ({
    symbol: c.symbol,
    closedAt: new Date(c.timestamp).toISOString(),
    netPnl: round2(c.netRealizedPnl),
    volume: typeof c.volume === "number" ? c.volume : null,
  });
  const byPnl = [...closes].sort((a, b) => a.netRealizedPnl - b.netRealizedPnl);

  return {
    from: closes.length > 0 ? new Date(Math.min(...byTime)).toISOString() : null,
    to: closes.length > 0 ? new Date(Math.max(...byTime)).toISOString() : null,
    closes: closes.length,
    wins,
    losses,
    breakeven: closes.length - wins - losses,
    winRatePercent: closes.length > 0 ? round1((wins / closes.length) * 100) : null,
    netPnl: round2(grossProfit - grossLoss),
    grossProfit: round2(grossProfit),
    grossLoss: round2(grossLoss),
    profitFactor: grossLoss > 0 ? round2(grossProfit / grossLoss) : null,
    avgWin: wins > 0 ? round2(grossProfit / wins) : null,
    avgLoss: losses > 0 ? round2(grossLoss / losses) : null,
    totalCommission: round2(totalCommission),
    totalSwap: round2(totalSwap),
    bySymbol: [...bySymbol.entries()]
      .map(([symbol, v]) => ({
        symbol,
        closes: v.closes,
        netPnl: round2(v.netPnl),
        winRatePercent: round1((v.wins / v.closes) * 100),
      }))
      .sort((a, b) => Math.abs(b.netPnl) - Math.abs(a.netPnl))
      .slice(0, TOP_SYMBOLS),
    byDay: [...byDay.entries()]
      .sort(([a], [b]) => (a < b ? 1 : -1))
      .slice(0, TOP_DAYS)
      .map(([day, v]) => ({ day, closes: v.closes, netPnl: round2(v.netPnl) })),
    worstCloses: byPnl.filter((c) => c.netRealizedPnl < 0).slice(0, TOP_TRADES).map(toClose),
    bestCloses: byPnl
      .filter((c) => c.netRealizedPnl > 0)
      .slice(-TOP_TRADES)
      .reverse()
      .map(toClose),
    unknownSymbolCloses,
  };
}

function finiteOr0(n: number | undefined): number {
  return typeof n === "number" && Number.isFinite(n) ? n : 0;
}

function round2(n: number): number {
  return Math.round(n * 100) / 100;
}

function round1(n: number): number {
  return Math.round(n * 10) / 10;
}
