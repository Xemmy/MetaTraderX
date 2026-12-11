import type {
  GetTradeHistoryPayload,
  NewsFeedPayload,
  RegimeSnapshotPayload,
  StructureSnapshotPayload,
  TradeHistoryEntryPayload,
} from "../schemas/types";
import { TRADE_HISTORY_MAX_LIMIT } from "../schemas/getTradeHistory.schema";
import { asRecord } from "../utils/asRecord";
import { summarizeTradeHistory } from "./historySummary";
import type { ToolDefinition } from "./llmProvider";
import { EA_CONFIG_ALLOWED, EA_CONFIG_DENIED_FIELDS } from "./proposals";

/**
 * The read-only lookups the assistant may make mid-answer.
 *
 * This file is the enforcement point for "the assistant cannot act": every
 * tool reads from [AssistantDataSource], an interface that exposes caches and
 * the journal and nothing else -- no socket, no relay, no order path. A new
 * tool cannot reach a trade function because none is reachable from here.
 * The one non-`get_` tool, propose_settings_change (proposals.ts), is
 * dispatched separately and can only append to a ProposalSink that the app
 * later renders as a confirm card -- it has no send path either.
 *
 * Account scope is fixed by the caller (wsServer.ts builds one data source per
 * question, already bound to the asking connection's account). No tool takes an
 * account id; the model cannot ask for another account's data.
 *
 * Inputs are untrusted model output: every executor validates and clamps its
 * own arguments. Outputs are allow-listed field by field, mirroring the
 * app-built snapshot's redaction (schemas/types.ts's AssistantContextPayload):
 * no ticket ids, magic numbers, raw account id or server name.
 */
export interface AssistantDataSource {
  /** Latest cached ACCOUNT_INFO payload for the bound account, if any. */
  accountInfo(): unknown;
  /** Latest cached open positions / working orders (EA-shaped, untyped on the bridge). */
  positions(): unknown[];
  pendingOrders(): unknown[];
  /** Same builders the app's own GET_*_SNAPSHOT replies use, so the assistant and the screens can't disagree. */
  regimeSnapshot(symbol: string): RegimeSnapshotPayload;
  structureSnapshot(symbol: string): StructureSnapshotPayload;
  lastTick(): { symbol: string; bid: number; ask: number } | undefined;
  tradeHistory(filter: GetTradeHistoryPayload): TradeHistoryEntryPayload[];
  news(): NewsFeedPayload;
  /** Latest cached EA_CONFIG payload for the bound account, if any. */
  eaConfig(): unknown;
  nowMs(): number;
}

export interface AssistantTool {
  definition: ToolDefinition;
  execute(input: Record<string, unknown>, data: AssistantDataSource): unknown;
}

const DAY_MS = 24 * 60 * 60 * 1000;
const MAX_HISTORY_DAYS = 365;
const DEFAULT_HISTORY_ENTRIES = 20;
const MAX_HISTORY_ENTRIES = 50;
const MAX_NEWS_EVENTS = 15;
const MAX_NEWS_HEADLINES = 10;
/** A single tool result above this is replaced by an error, so one runaway payload can't blow up the prompt. */
export const MAX_TOOL_RESULT_CHARS = 8000;

const POSITION_KEYS = [
  "tranche",
  "symbol",
  "direction",
  "volume",
  "openPrice",
  "currentPrice",
  "sl",
  "tp",
  "floatingPnl",
  "swap",
  "commission",
  "isManaged",
] as const;

const PENDING_ORDER_KEYS = ["tranche", "symbol", "type", "direction", "volume", "price", "sl", "tp", "expiry", "level"] as const;

const ACCOUNT_KEYS = [
  "balance",
  "equity",
  "currency",
  "leverage",
  "marginFree",
  "marginMode",
  "marginSoCall",
  "marginSoStopOut",
  "marginSoMode",
  "tradeMode",
] as const;

const noArgs = { type: "object", properties: {}, additionalProperties: false } as const;

const symbolArg = {
  type: "object",
  properties: {
    symbol: { type: "string", description: "Broker symbol, e.g. XAUUSD or EURUSDm." },
  },
  required: ["symbol"],
  additionalProperties: false,
} as const;

const historyFilterProps = {
  symbol: { type: "string", description: "Only this symbol. Omit for all symbols." },
  sinceDays: {
    type: "integer",
    minimum: 1,
    maximum: MAX_HISTORY_DAYS,
    description: "Only the last N days. Omit for everything the journal holds.",
  },
} as const;

export const ASSISTANT_TOOLS: AssistantTool[] = [
  {
    definition: {
      name: "get_account",
      description:
        "Balance, equity, currency, leverage, free margin, margin mode and stop-out levels. " +
        "Returns available:false if the terminal has not reported yet.",
      inputSchema: noArgs,
    },
    execute: (_input, data) => {
      const info = asRecord(data.accountInfo());
      if (!info) return { available: false };
      return { available: true, ...pickKeys(info, ACCOUNT_KEYS) };
    },
  },
  {
    definition: {
      name: "get_ea_settings",
      description:
        "Current values (effective) and allowed ranges (bounds) of the EA settings the trader can change: " +
        "Auto SL (manualRiskGuard), Auto TP (manualTpGuard), kill switch, breakevens, trail, virtual SL/TP, " +
        "basket scope, reversal guard, rescue. Returns available:false if the EA has not reported yet.",
      inputSchema: noArgs,
    },
    execute: (_input, data) => {
      const config = asRecord(data.eaConfig());
      if (!config) return { available: false };
      const groups: Record<string, unknown> = {};
      for (const [group, fields] of Object.entries(EA_CONFIG_ALLOWED)) {
        const g = asRecord(config[group]);
        if (!g) continue;
        const keep = (src: unknown): Record<string, unknown> => {
          const rec = asRecord(src) ?? {};
          const denied = EA_CONFIG_DENIED_FIELDS[group] ?? [];
          return Object.fromEntries(
            Object.entries(rec).filter(([k]) => !denied.includes(k) && (fields === null || fields.includes(k)))
          );
        };
        groups[group] = { effective: keep(g.effective), bounds: keep(g.bounds) };
      }
      return { available: true, groups };
    },
  },
  {
    definition: {
      name: "get_positions",
      description:
        "Every open position with entry price, current price, stop-loss and take-profit (0 means unset), " +
        "volume, floating P&L, swap and commission, plus the tranche label (e.g. Grid-L3, Manual).",
      inputSchema: noArgs,
    },
    execute: (_input, data) => {
      const positions = data.positions().map((p) => pickKeys(asRecord(p), POSITION_KEYS));
      return { count: positions.length, positions: positions.slice(0, 100), truncated: positions.length > 100 };
    },
  },
  {
    definition: {
      name: "get_pending_orders",
      description: "Working (not yet filled) limit/stop orders and grid legs: entry price, volume, SL/TP, expiry.",
      inputSchema: noArgs,
    },
    execute: (_input, data) => {
      const orders = data.pendingOrders().map((o) => pickKeys(asRecord(o), PENDING_ORDER_KEYS));
      return { count: orders.length, orders: orders.slice(0, 100), truncated: orders.length > 100 };
    },
  },
  {
    definition: {
      name: "get_price",
      description:
        "The most recent bid/ask the bridge has seen for the account. It holds ONE symbol's tick, " +
        "so check the returned symbol matches what you were asked about.",
      inputSchema: noArgs,
    },
    execute: (_input, data) => {
      const tick = data.lastTick();
      return tick ? { available: true, ...tick } : { available: false };
    },
  },
  {
    definition: {
      name: "get_market_regime",
      description:
        "RANGING vs TRENDING verdict for a symbol with ADX, ATR, SMA slope, the strategy recommendation, " +
        "reading age/staleness and the drawdown risk budget. Only the EA's chart symbol has data; " +
        "otherwise the reply says so.",
      inputSchema: symbolArg,
    },
    execute: (input, data) => {
      const symbol = requireSymbol(input);
      return symbol.error ?? data.regimeSnapshot(symbol.value);
    },
  },
  {
    definition: {
      name: "get_structure",
      description:
        "Multi-timeframe market structure for a symbol: macro/swing/entry biases, ranges and ATR, Asian-session " +
        "levels, points of interest, VWAP and bands, EMA 9/21, Stochastic RSI, directional bias with " +
        "confidence, entry zone / SL / TP levels, the invalidation note, and the nearest unfilled fair value gaps " +
        "above and below price per timeframe (fvgs; fvgTimeframes null = the EA does not report gaps). " +
        "Only the EA's chart symbol has data.",
      inputSchema: symbolArg,
    },
    execute: (input, data) => {
      const symbol = requireSymbol(input);
      return symbol.error ?? data.structureSnapshot(symbol.value);
    },
  },
  {
    definition: {
      name: "get_trade_history_summary",
      description:
        "Aggregates computed in code over the closed-trade journal: win rate, net/gross P&L, profit factor, " +
        "average win/loss, fees, per-symbol and per-day breakdown, best and worst closes. " +
        "Use this for any 'how am I doing / what is losing me money' question instead of adding up raw rows.",
      inputSchema: { type: "object", properties: historyFilterProps, additionalProperties: false },
    },
    execute: (input, data) => {
      const filter = historyFilter(input, data.nowMs(), TRADE_HISTORY_MAX_LIMIT);
      const entries = data.tradeHistory(filter);
      return {
        journalCovers: "only trades this bridge recorded while the journal was enabled",
        // Hitting the read cap means older closes were silently left out of the aggregate.
        possiblyIncomplete: entries.length >= TRADE_HISTORY_MAX_LIMIT,
        summary: summarizeTradeHistory(entries),
      };
    },
  },
  {
    definition: {
      name: "get_trade_history",
      description:
        `The most recent individual journal entries (fills and closes), newest first, up to ${MAX_HISTORY_ENTRIES}. ` +
        "Use get_trade_history_summary for totals; use this only to inspect specific trades.",
      inputSchema: {
        type: "object",
        properties: {
          ...historyFilterProps,
          limit: { type: "integer", minimum: 1, maximum: MAX_HISTORY_ENTRIES },
        },
        additionalProperties: false,
      },
    },
    execute: (input, data) => {
      const limit = clampInt(input.limit, 1, MAX_HISTORY_ENTRIES) ?? DEFAULT_HISTORY_ENTRIES;
      const entries = data.tradeHistory(historyFilter(input, data.nowMs(), limit));
      return {
        count: entries.length,
        entries: entries.map((e) => ({
          symbol: e.symbol,
          status: e.status,
          at: new Date(e.timestamp).toISOString(),
          price: e.price ?? null,
          volume: e.volume ?? null,
          profit: e.profit ?? null,
          commission: e.commission ?? null,
          swap: e.swap ?? null,
          netRealizedPnl: e.netRealizedPnl ?? null,
          tranche: e.tranche ?? null,
        })),
      };
    },
  },
  {
    definition: {
      name: "get_news",
      description:
        "Upcoming/recent economic calendar events (with impact) and the latest headlines. Global, not per-symbol: " +
        "filter by currency yourself. Returns available:false when no news provider is configured.",
      inputSchema: {
        type: "object",
        properties: {
          currency: { type: "string", description: "Only calendar events for this currency code, e.g. USD." },
        },
        additionalProperties: false,
      },
    },
    execute: (input, data) => {
      const feed = data.news();
      if (!feed.available) return { available: false };
      const currency = typeof input.currency === "string" ? input.currency.trim().toUpperCase() : "";
      const events = feed.events.filter((e) => currency === "" || e.currency.toUpperCase() === currency);
      return {
        available: true,
        stale: feed.stale,
        events: events.slice(0, MAX_NEWS_EVENTS).map((e) => ({
          at: new Date(e.at).toISOString(),
          currency: e.currency,
          title: e.title,
          impact: e.impact,
          actual: e.actual ?? null,
          forecast: e.forecast ?? null,
          previous: e.previous ?? null,
        })),
        headlines: feed.headlines.slice(0, MAX_NEWS_HEADLINES).map((h) => ({
          at: new Date(h.at).toISOString(),
          source: h.source,
          title: h.title,
        })),
      };
    },
  },
];

export const ASSISTANT_TOOL_DEFINITIONS: ToolDefinition[] = ASSISTANT_TOOLS.map((t) => t.definition);

const toolsByName = new Map(ASSISTANT_TOOLS.map((t) => [t.definition.name, t]));

/** True for a tool the bridge actually defines -- a model can request a name it invented. */
export function isAssistantTool(name: string): boolean {
  return toolsByName.has(name);
}

/**
 * Runs one model-requested tool and returns the text handed back to the model.
 * Never throws: an unknown tool, bad arguments or an executor bug becomes an
 * `{"error": ...}` the model can read and recover from, so one bad lookup
 * doesn't fail the trader's whole question.
 */
export function executeAssistantTool(name: string, input: Record<string, unknown>, data: AssistantDataSource): string {
  const tool = toolsByName.get(name);
  if (!tool) return JSON.stringify({ error: `Unknown tool "${name}".` });

  let json: string;
  try {
    json = JSON.stringify(tool.execute(input, data));
  } catch {
    return JSON.stringify({ error: "The lookup failed." });
  }
  if (json.length > MAX_TOOL_RESULT_CHARS) {
    return JSON.stringify({ error: "Result too large -- ask again with a narrower filter (symbol, sinceDays, limit)." });
  }
  return json;
}

function historyFilter(input: Record<string, unknown>, nowMs: number, limit: number): GetTradeHistoryPayload {
  const days = clampInt(input.sinceDays, 1, MAX_HISTORY_DAYS);
  const symbol = typeof input.symbol === "string" && input.symbol.trim() !== "" ? input.symbol.trim() : undefined;
  return {
    ...(symbol ? { symbol } : {}),
    ...(days !== undefined ? { since: nowMs - days * DAY_MS } : {}),
    limit,
  };
}

function requireSymbol(input: Record<string, unknown>): { value: string; error?: undefined } | { value: ""; error: { error: string } } {
  const symbol = typeof input.symbol === "string" ? input.symbol.trim() : "";
  if (symbol === "" || symbol.length > 16) return { value: "", error: { error: "symbol is required (e.g. XAUUSD)." } };
  return { value: symbol };
}

function clampInt(value: unknown, min: number, max: number): number | undefined {
  if (typeof value !== "number" || !Number.isFinite(value)) return undefined;
  return Math.min(max, Math.max(min, Math.trunc(value)));
}

function pickKeys(source: Record<string, unknown> | null, keys: readonly string[]): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (!source) return out;
  for (const key of keys) {
    if (key in source) out[key] = source[key];
  }
  return out;
}
