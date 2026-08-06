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
 * One EA-reported working/pending order, same defensive extraction as
 * [ExposurePosition]. `price` is the resting entry (ORDER_PRICE_OPEN) and
 * stands in for `openPrice`: where the order WOULD fill is the only cost
 * basis a not-yet-filled leg has.
 */
export interface ExposurePendingOrder {
  symbol: string;
  volume: number;
  price?: number;
  sl?: number;
}

/**
 * Cumulative Exposure & Risk Engine (backend half): groups the EA's open
 * positions and working orders by symbol into the lightweight state object
 * the app's CumulativeRiskPreview widget renders -- `open_lots` (open
 * volume), `pending_lots` (resting volume), and `active_risk_usd` (sum of
 * each protected leg's price-distance-to-stop converted to account-currency
 * dollars).
 *
 * `pendingOrders` defaults to empty so the pre-existing positions-only call
 * shape keeps working unchanged -- including against an EA build older than
 * BASKET_STATUS's `pendingOrders` field, which reports open positions only
 * and for which `pending_lots` correctly stays 0.
 *
 * A resting order contributes to `active_risk_usd` on exactly the same terms
 * an open position does, deliberately: a grid's pending legs all share the
 * ladder's one outer stop, so the dollars at stake if they fill are already
 * determined and belong in the same total. What differs is only the cost
 * basis -- an open position risks from where it actually filled, a pending
 * order from where it would.
 *
 * A leg contributes to its lot total regardless of whether its stop-loss is
 * known, but only contributes to `active_risk_usd` when its entry price, a
 * real (non-zero) stop-loss, and this symbol's tick meta are all known --
 * there is no reliable USD conversion without all three.
 *
 * Positions the EA does NOT own (hand-opened, or another EA's) are counted
 * here, deliberately and unlike `totalFloatingPnl`. Exposure is a question
 * about the account, not about the EA: a 0.5-lot hand-opened gold position
 * is half a lot of real gold risk whoever opened it, and leaving it out
 * under-reported exactly the thing this engine exists to show. That is safe
 * here precisely because nothing BLOCKS on this number -- it feeds the app's
 * CumulativeRiskPreview display only, whereas `totalFloatingPnl` gates new
 * orders through drawdownGuard.ts and therefore stays EA-owned-only.
 *
 * One consequence worth knowing when reading the output: a hand-opened
 * position usually carries no stop, so it adds to `open_lots` while adding
 * nothing to `active_risk_usd`. That combination is honest -- unbounded risk
 * genuinely cannot be expressed as a dollar figure -- but it means the two
 * columns can look inconsistent for accounts trading by hand.
 */
export function computeSymbolExposure(
  positions: readonly ExposurePosition[],
  metaBySymbol: ReadonlyMap<string, SymbolExposureMeta>,
  pendingOrders: readonly ExposurePendingOrder[] = []
): SymbolExposureEntry[] {
  const bySymbol = new Map<string, { openLots: number; pendingLots: number; activeRiskUsd: number }>();

  const entryFor = (symbol: string) => {
    const existing = bySymbol.get(symbol);
    if (existing) return existing;
    const created = { openLots: 0, pendingLots: 0, activeRiskUsd: 0 };
    bySymbol.set(symbol, created);
    return created;
  };

  for (const position of positions) {
    if (!position.symbol || !(position.volume > 0)) continue;
    const entry = entryFor(position.symbol);
    entry.openLots += position.volume;

    const meta = metaBySymbol.get(position.symbol);
    if (meta && meta.tickSize > 0 && position.openPrice && position.sl) {
      const distance = Math.abs(position.openPrice - position.sl);
      entry.activeRiskUsd += (distance / meta.tickSize) * meta.tickValue * position.volume;
    }
  }

  for (const order of pendingOrders) {
    if (!order.symbol || !(order.volume > 0)) continue;
    const entry = entryFor(order.symbol);
    entry.pendingLots += order.volume;

    const meta = metaBySymbol.get(order.symbol);
    if (meta && meta.tickSize > 0 && order.price && order.sl) {
      const distance = Math.abs(order.price - order.sl);
      entry.activeRiskUsd += (distance / meta.tickSize) * meta.tickValue * order.volume;
    }
  }

  return [...bySymbol.entries()]
    .map(([symbol, { openLots, pendingLots, activeRiskUsd }]) => ({
      symbol,
      openLots: round2(openLots),
      pendingLots: round2(pendingLots),
      activeRiskUsd: round2(activeRiskUsd),
    }))
    .sort((a, b) => a.symbol.localeCompare(b.symbol));
}

function round2(value: number): number {
  return Math.round(value * 100) / 100;
}
