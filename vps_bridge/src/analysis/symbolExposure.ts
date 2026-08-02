import type { SymbolExposureEntry } from "../schemas/types";

/** Per-symbol trading specs needed to convert a price-distance stop-loss into a USD risk figure -- same shape wsServer.ts already caches per account for the slippage guard, just keyed per-symbol here instead of chart-symbol-only. */
export interface SymbolExposureMeta {
  tickValue: number;
  tickSize: number;
}

/**
 * One EA-reported open position, trimmed to the fields exposure math needs.
 * `BasketStatusPayload.positions` is `unknown[]` on the wire (see
 * schemas/types.ts) -- callers extract this shape defensively before handing
 * it to [computeSymbolExposure].
 */
export interface ExposurePosition {
  symbol: string;
  volume: number;
  /** Entry price; 0/undefined treated as "unknown", contributes no risk. */
  openPrice?: number;
  /** Current stop-loss; 0/undefined means unprotected (MT5's convention for "no stop"), contributes no risk. */
  sl?: number;
}

/**
 * Cumulative Exposure & Risk Engine (backend half): groups the EA's
 * currently open positions by symbol into the lightweight state object the
 * app's CumulativeRiskPreview widget renders -- `open_lots` (total volume),
 * `pending_lots`, and `active_risk_usd` (sum of each protected position's
 * price-distance-to-stop converted to account-currency dollars).
 *
 * `pending_lots` is always 0: BASKET_STATUS (mt5_ea/BasketManager.mqh's
 * SendBasketStatus) reports open positions only -- MT5 working/pending
 * orders aren't part of that broadcast, so there is nothing here to sum.
 * The field stays in the payload so the app's contract doesn't change if a
 * future EA build starts reporting them.
 *
 * A position contributes to `open_lots` regardless of whether its stop-loss
 * is known, but only contributes to `active_risk_usd` when both its entry
 * price, a real (non-zero) stop-loss, and this symbol's tick meta are all
 * known -- there is no reliable USD conversion without all three.
 */
export function computeSymbolExposure(
  positions: readonly ExposurePosition[],
  metaBySymbol: ReadonlyMap<string, SymbolExposureMeta>
): SymbolExposureEntry[] {
  const bySymbol = new Map<string, { openLots: number; activeRiskUsd: number }>();

  for (const position of positions) {
    if (!position.symbol || !(position.volume > 0)) continue;
    const entry = bySymbol.get(position.symbol) ?? { openLots: 0, activeRiskUsd: 0 };
    entry.openLots += position.volume;

    const meta = metaBySymbol.get(position.symbol);
    if (meta && meta.tickSize > 0 && position.openPrice && position.sl) {
      const distance = Math.abs(position.openPrice - position.sl);
      entry.activeRiskUsd += (distance / meta.tickSize) * meta.tickValue * position.volume;
    }

    bySymbol.set(position.symbol, entry);
  }

  return [...bySymbol.entries()]
    .map(([symbol, { openLots, activeRiskUsd }]) => ({
      symbol,
      openLots: round2(openLots),
      pendingLots: 0,
      activeRiskUsd: round2(activeRiskUsd),
    }))
    .sort((a, b) => a.symbol.localeCompare(b.symbol));
}

function round2(value: number): number {
  return Math.round(value * 100) / 100;
}
