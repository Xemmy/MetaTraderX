import { describe, expect, it, vi } from "vitest";
import {
  ASSISTANT_TOOLS,
  ASSISTANT_TOOL_DEFINITIONS,
  MAX_TOOL_RESULT_CHARS,
  executeAssistantTool,
  isAssistantTool,
  type AssistantDataSource,
} from "../src/assistant/tools";
import type { TradeHistoryEntryPayload } from "../src/schemas/types";

const NOW = Date.UTC(2026, 9, 27, 12, 0, 0);

function dataSource(overrides: Partial<AssistantDataSource> = {}): AssistantDataSource {
  return {
    accountInfo: () => undefined,
    positions: () => [],
    pendingOrders: () => [],
    regimeSnapshot: (symbol) => ({ symbol }) as never,
    structureSnapshot: (symbol) => ({ symbol }) as never,
    lastTick: () => undefined,
    tradeHistory: () => [],
    news: () => ({ fetchedAt: 0, stale: false, available: false, events: [], headlines: [] }),
    eaConfig: () => undefined,
    nowMs: () => NOW,
    ...overrides,
  };
}

const run = (name: string, input: Record<string, unknown>, data = dataSource()) => JSON.parse(executeAssistantTool(name, input, data));

describe("assistant tool definitions", () => {
  it("has unique names and object input schemas", () => {
    const names = ASSISTANT_TOOL_DEFINITIONS.map((d) => d.name);
    expect(new Set(names).size).toBe(names.length);
    for (const d of ASSISTANT_TOOL_DEFINITIONS) expect(d.inputSchema.type).toBe("object");
  });

  it("offers nothing that could place, modify or close a trade", () => {
    for (const t of ASSISTANT_TOOLS) {
      expect(t.definition.name).toMatch(/^get_/);
    }
  });

  it("keeps propose_settings_change out of the read-only tool list (it is dispatched separately)", () => {
    expect(isAssistantTool("propose_settings_change")).toBe(false);
  });

  it("get_ea_settings allow-lists groups and fields", () => {
    const data = dataSource({
      eaConfig: () => ({
        manualRiskGuard: { effective: { enabled: true, riskPercent: 1, secret: 1 }, bounds: { riskPercent: { min: 0.1, max: 100 } } },
        rescue: { effective: { maxConcurrent: 2, defaultHedgeSlUsd: 5 }, bounds: {} },
        somethingElse: { effective: { x: 1 } },
      }),
    });
    const out = run("get_ea_settings", {}, data);
    expect(out.available).toBe(true);
    expect(out.groups.manualRiskGuard.effective).toEqual({ enabled: true, riskPercent: 1 });
    expect(out.groups.rescue.effective).toEqual({ maxConcurrent: 2 });
    expect(out.groups.somethingElse).toBeUndefined();
    expect(run("get_ea_settings", {}).available).toBe(false);
  });

  it("recognises only tools it defines", () => {
    expect(isAssistantTool("get_positions")).toBe(true);
    expect(isAssistantTool("close_all_positions")).toBe(false);
  });
});

describe("executeAssistantTool", () => {
  it("returns an error object for an unknown tool rather than throwing", () => {
    expect(run("execute_order", {})).toEqual({ error: 'Unknown tool "execute_order".' });
  });

  it("turns an executor failure into an error object", () => {
    const data = dataSource({
      positions: () => {
        throw new Error("boom");
      },
    });
    expect(run("get_positions", {}, data)).toEqual({ error: "The lookup failed." });
  });

  it("replaces an oversized result with a narrow-your-query error", () => {
    const big = Array.from({ length: 100 }, () => ({ symbol: "X".repeat(200) }));
    const out = executeAssistantTool("get_positions", {}, dataSource({ positions: () => big }));
    expect(out.length).toBeLessThanOrEqual(MAX_TOOL_RESULT_CHARS);
    expect(JSON.parse(out).error).toMatch(/too large/i);
  });

  it("get_account allow-lists fields: no account id or server name", () => {
    const out = run(
      "get_account",
      {},
      dataSource({ accountInfo: () => ({ accountId: "99887766", server: "Broker-Live", broker: "B", balance: 100, equity: 90, currency: "USD", leverage: 500 }) })
    );
    expect(out).toEqual({ available: true, balance: 100, equity: 90, currency: "USD", leverage: 500 });
  });

  it("get_account reports unavailable before the terminal has reported", () => {
    expect(run("get_account", {})).toEqual({ available: false });
  });

  it("get_positions drops ticket, order id and magic number", () => {
    const out = run(
      "get_positions",
      {},
      dataSource({ positions: () => [{ ticket: 1, orderId: "o", magic: 7, symbol: "XAUUSD", direction: "BUY", volume: 0.1, openPrice: 2400, sl: 2390, tp: 0, floatingPnl: -5 }] })
    );
    expect(out.count).toBe(1);
    expect(out.positions[0]).toEqual({ symbol: "XAUUSD", direction: "BUY", volume: 0.1, openPrice: 2400, sl: 2390, tp: 0, floatingPnl: -5 });
  });

  it("get_market_regime and get_structure require a symbol", () => {
    expect(run("get_market_regime", {}).error).toMatch(/symbol is required/);
    expect(run("get_structure", { symbol: 5 }).error).toMatch(/symbol is required/);
    expect(run("get_structure", { symbol: "XAUUSD" }).symbol).toBe("XAUUSD");
  });

  it("get_trade_history_summary passes a since filter derived from sinceDays and the max limit", () => {
    const tradeHistory = vi.fn(() => [] as TradeHistoryEntryPayload[]);
    run("get_trade_history_summary", { sinceDays: 7, symbol: " XAUUSD " }, dataSource({ tradeHistory }));
    expect(tradeHistory).toHaveBeenCalledWith({ symbol: "XAUUSD", since: NOW - 7 * 86_400_000, limit: 1000 });
  });

  it("get_trade_history clamps a model-supplied limit and sinceDays", () => {
    const tradeHistory = vi.fn(() => [] as TradeHistoryEntryPayload[]);
    run("get_trade_history", { limit: 99_999, sinceDays: -3 }, dataSource({ tradeHistory }));
    expect(tradeHistory).toHaveBeenCalledWith({ since: NOW - 86_400_000, limit: 50 });
  });

  it("get_trade_history strips the account id, ticket and order id from entries", () => {
    const entry: TradeHistoryEntryPayload = {
      accountId: "99887766",
      ticket: 42,
      orderId: "ord",
      symbol: "EURUSD",
      status: "CLOSED",
      volume: 0.2,
      netRealizedPnl: -12.5,
      timestamp: NOW,
    };
    const out = run("get_trade_history", {}, dataSource({ tradeHistory: () => [entry] }));
    expect(JSON.stringify(out)).not.toMatch(/99887766|"ticket"|"orderId"/);
    expect(out.entries[0]).toMatchObject({ symbol: "EURUSD", netRealizedPnl: -12.5 });
  });

  it("flags a summary built from a journal read that hit the cap as possibly incomplete", () => {
    const entries = Array.from({ length: 1000 }, (_, i) => ({
      accountId: "1", ticket: i, orderId: "o", symbol: "A", status: "CLOSED" as const, netRealizedPnl: 1, timestamp: NOW,
    }));
    expect(run("get_trade_history_summary", {}, dataSource({ tradeHistory: () => entries })).possiblyIncomplete).toBe(true);
  });

  it("get_news filters calendar events by currency and reports unavailable when unconfigured", () => {
    expect(run("get_news", {})).toEqual({ available: false });
    const feed = {
      fetchedAt: NOW, stale: false, available: true,
      events: [
        { at: NOW, currency: "USD", title: "NFP", impact: "HIGH" as const },
        { at: NOW, currency: "EUR", title: "CPI", impact: "MEDIUM" as const },
      ],
      headlines: [],
    };
    const out = run("get_news", { currency: "usd" }, dataSource({ news: () => feed }));
    expect(out.events.map((e: { title: string }) => e.title)).toEqual(["NFP"]);
  });
});
