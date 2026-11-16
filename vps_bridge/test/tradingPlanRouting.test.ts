/**
 * The trading plan end to end through the real WsRelayServer: a plan is set
 * with a signed SET_TRADING_PLAN, EA frames arrive the way relay.ts hands
 * them over (`broadcast`), and signed commands are refused or delivered.
 * Same harness as alertRulesRouting.test.ts: only TLS construction is
 * stubbed.
 */
import { EventEmitter } from "node:events";
import * as os from "node:os";
import * as path from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("node:fs", async (importOriginal) => ({
  ...(await importOriginal<typeof import("node:fs")>()),
  readFileSync: () => "",
}));
vi.mock("node:https", async (importOriginal) => ({
  ...(await importOriginal<typeof import("node:https")>()),
  createServer: () => new EventEmitter(),
}));

import * as fs from "node:fs";
import { config } from "../src/config";
import { computeSignature } from "../src/security/hmac";
import { WsRelayServer } from "../src/ws/wsServer";
import { TradingPlanStore } from "../src/plan/tradingPlanStore";
import { criticalEventNotifier } from "../src/notifications/criticalEventNotifier";

interface Sent {
  type: string;
  code?: string;
  detail?: string;
  accountId?: string;
  orderId?: string;
  payload?: Record<string, unknown>;
}

const SEC = 1000;
/** Monday 2026-11-16 10:00 UTC. */
const T0 = Date.UTC(2026, 10, 16, 10, 0, 0);
const A = "25049779";
const B = "11112222";

let nonceSeq = 0;
let orderSeq = 0;

function makeServer(opts: { scopedTo?: string[]; store?: TradingPlanStore; connected?: string[] } = {}) {
  const server = new WsRelayServer();
  const internals = server as unknown as {
    clients: Map<unknown, { id: string; missedHeartbeats: number; deviceId: string; accounts?: ReadonlySet<string> }>;
    handleMessage(socket: unknown, clientId: string, data: Buffer): void;
    handleConnection(socket: unknown, request: unknown): void;
  };
  const delivered: { type: string; accountId?: string; targets?: string[] }[] = [];
  server.onMessage((type, _payload, meta) => {
    delivered.push({ type, accountId: meta.accountId, targets: meta.deliveryTargets });
    return { delivered: true };
  });
  server.onConnectedAccounts(() => opts.connected ?? [A]);
  if (opts.store) server.attachTradingPlanStore(opts.store);

  const sent: Sent[] = [];
  const socket = { readyState: 1, send: (frame: string) => sent.push(JSON.parse(frame)) };
  internals.clients.set(socket, {
    id: "client-1",
    missedHeartbeats: 0,
    deviceId: "phone",
    accounts: opts.scopedTo ? new Set(opts.scopedTo) : undefined,
  });

  const send = (type: string, payload: unknown, accountId?: string, broadcast?: boolean) => {
    const timestamp = Date.now();
    const nonce = `plan-test-${++nonceSeq}`;
    const signature = computeSignature(config.hmac.secret, type, timestamp, nonce, payload, accountId, broadcast);
    const envelope = { type, timestamp, nonce, signature, payload, ...(accountId ? { accountId } : {}), ...(broadcast ? { broadcast } : {}) };
    internals.handleMessage(socket, "client-1", Buffer.from(JSON.stringify(envelope)));
  };
  const eaReports = (balance: number, equity: number, accountId = A) =>
    server.broadcast("ACCOUNT_INFO", { broker: "Demo", accountId, balance, equity, currency: "USD", leverage: 100, server: "Demo-1" }, accountId);
  const order = (accountId?: string, extra: Record<string, unknown> = {}, broadcast?: boolean) => {
    const orderId = `o-${++orderSeq}`;
    send("EXECUTE_ORDER", { orderId, symbol: "EURUSD", side: "BUY", volume: 0.1, stopLoss: 1.09, ...extra }, accountId, broadcast);
    return orderId;
  };
  /** Replies to commands: everything except the frames the socket merely relays. */
  const replies = () => sent.filter((m) => m.type === "ACK" || m.type === "ERROR");
  const planStates = () => sent.filter((m) => m.type === "TRADING_PLAN_STATE");
  return { server, internals, send, sent, replies, planStates, delivered, eaReports, order };
}

const PLAN = { rules: { dailyLossLimitPercent: 2 }, dayOffsetMinutes: 0, commitment: true };

describe("trading plan routing", () => {
  let dir: string;
  let store: TradingPlanStore;

  beforeEach(() => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(T0);
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "plan-routing-test-"));
    store = new TradingPlanStore(path.join(dir, "trading-plans.json"));
  });

  afterEach(async () => {
    await store.flush();
    vi.useRealTimers();
    vi.restoreAllMocks();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  describe("SET_TRADING_PLAN", () => {
    it("stores the plan and answers with TRADING_PLAN_STATE, never forwarding to an EA", () => {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      expect(ctx.planStates()).toHaveLength(1);
      expect(ctx.planStates()[0]).toMatchObject({
        accountId: A,
        payload: { accountId: A, plan: { rules: { dailyLossLimitPercent: 2 }, commitment: true }, pending: null, lock: null, day: { startBalance: 10_000 } },
      });
      expect(ctx.replies()).toEqual([]);
      expect(ctx.delivered).toEqual([]);
    });

    it("resolves the single connected terminal when no account is named", () => {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", PLAN);
      expect(ctx.planStates()[0].accountId).toBe(A);
    });

    it("refuses a scoped device, even for its own account", () => {
      const ctx = makeServer({ store, scopedTo: [A] });
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["PLAN_NOT_AUTHORIZED"]);
      expect(store.has(A)).toBe(false);
    });

    it("refuses an account the bridge has never heard of", () => {
      const ctx = makeServer({ store });
      ctx.send("SET_TRADING_PLAN", PLAN, "99999999");
      expect(ctx.replies().map((m) => m.code)).toEqual(["PLAN_ACCOUNT_UNKNOWN"]);
      expect(store.has("99999999")).toBe(false);
    });

    it("refuses when several terminals are connected and none is named", () => {
      const ctx = makeServer({ store, connected: [A, B] });
      ctx.send("SET_TRADING_PLAN", PLAN);
      expect(ctx.replies().map((m) => m.code)).toEqual(["PLAN_ACCOUNT_UNKNOWN"]);
    });

    it("refuses a trading-hours window that ends before it starts", () => {
      const ctx = makeServer({ store });
      ctx.send("SET_TRADING_PLAN", { ...PLAN, rules: { tradingHours: { windows: [{ days: [1], start: 1320, end: 120 }] } } }, A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["INVALID_PAYLOAD"]);
      expect(store.has(A)).toBe(false);
    });

    it("answers PLAN_UNAVAILABLE when no store is attached", () => {
      const ctx = makeServer();
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["PLAN_UNAVAILABLE"]);
    });
  });

  describe("enforcement", () => {
    function locked() {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      vi.setSystemTime(T0 + SEC);
      ctx.eaReports(10_000, 9_790);
      return ctx;
    }

    it("delivers an order while the account is inside its plan", () => {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      ctx.order(A);
      expect(ctx.replies().map((m) => m.type)).toEqual(["ACK"]);
      expect(ctx.delivered.map((d) => d.type)).toEqual(["EXECUTE_ORDER"]);
    });

    it("pushes the lock to the app the moment the limit is reached, before any order", () => {
      const ctx = locked();
      const last = ctx.planStates().at(-1);
      expect(last?.payload?.lock).toMatchObject({ code: "PLAN_DAILY_LOSS", until: Date.UTC(2026, 10, 17) });
    });

    it("refuses an order once the daily loss limit is reached, naming the order", () => {
      const ctx = locked();
      const orderId = ctx.order(A);
      expect(ctx.replies()).toEqual([expect.objectContaining({ type: "ERROR", code: "PLAN_DAILY_LOSS", orderId, accountId: A })]);
      expect(ctx.delivered).toEqual([]);
    });

    it("cannot be overridden with Trade Anyway", () => {
      const ctx = locked();
      ctx.order(A, { overrideGuard: "SLIPPAGE_EXCEEDED" });
      expect(ctx.replies().map((m) => m.code)).toEqual(["PLAN_DAILY_LOSS"]);
    });

    it.each([
      ["DEPLOY_STRATEGY_Z_VWAP", { deployId: "z-1", symbol: "EURUSD", totalRiskPercent: 1 }],
      ["REVERSE_ALL", {}],
      ["ACTIVATE_DORMANT_GRID", { orderId: "g-1" }],
      ["ENABLE_AUTO_STRATEGY", {}],
    ])("refuses %s during a lock", (type, payload) => {
      const ctx = locked();
      ctx.send(type, payload, A);
      const codes = ctx.replies().map((m) => m.code);
      // A payload this test got wrong would fail schema validation instead,
      // which would prove nothing about the plan.
      expect(codes).toEqual(["PLAN_DAILY_LOSS"]);
      expect(ctx.delivered).toEqual([]);
    });

    it.each([
      ["CLOSE_ALL", {}],
      ["CLOSE_POSITION", { ticket: 123456 }],
      ["PANIC_BREAKEVEN", {}],
      ["CANCEL_PENDINGS", {}],
      ["MODIFY_SL_TP", { ticket: 123456, sl: 1.08 }],
      ["DISABLE_AUTO_STRATEGY", {}],
    ])("never refuses %s during a lock: getting out always works", (type, payload) => {
      const ctx = locked();
      ctx.send(type, payload, A);
      expect(ctx.replies().map((m) => m.code ?? m.type)).toEqual(["ACK"]);
      expect(ctx.delivered.map((d) => d.type)).toEqual([type]);
    });

    it("counts the refusal in the state it pushes", () => {
      const ctx = locked();
      ctx.order(A);
      expect(ctx.planStates().at(-1)?.payload?.day).toMatchObject({ refusals: 1, entries: 0 });
    });

    it("counts a delivered entry, and refuses the one past the daily maximum", () => {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", { ...PLAN, rules: { maxEntriesPerDay: 2 } }, A);
      ctx.order(A);
      ctx.order(A);
      ctx.order(A);
      expect(ctx.replies().map((m) => m.code ?? m.type)).toEqual(["ACK", "ACK", "PLAN_MAX_ENTRIES"]);
      expect(ctx.delivered).toHaveLength(2);
      expect(ctx.planStates().at(-1)?.payload?.day).toMatchObject({ entries: 2, refusals: 1 });
    });

    it("does not count an order that reached no terminal", () => {
      const ctx = makeServer({ store });
      ctx.server.onMessage(() => ({ delivered: false, reason: "No MT5 terminal is connected" }));
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", { ...PLAN, rules: { maxEntriesPerDay: 2 } }, A);
      ctx.order(A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["TERMINAL_NOT_CONNECTED"]);
      expect(store.state(A)?.day.entries).toBe(0);
    });

    it("pauses after losing orders reported by the EA", () => {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", { ...PLAN, rules: { cooldown: { afterLosses: 2, minutes: 30 } } }, A);
      // No `ticket`: the server journals a close that has one, and this
      // test must not write into the bridge's real data folder.
      const close = (orderId: string, profit: number) =>
        ctx.server.broadcast("TRADE_UPDATE", { orderId, status: "CLOSED", profit, commission: 0, swap: 0, timestamp: Date.now() }, A);
      close("x-1", -40);
      close("x-2", -40);
      ctx.order(A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["PLAN_COOLDOWN"]);
      vi.setSystemTime(T0 + 31 * 60 * SEC);
      ctx.order(A);
      expect(ctx.replies().map((m) => m.code ?? m.type)).toEqual(["PLAN_COOLDOWN", "ACK"]);
    });

    it("refuses an order that risks more than the plan allows, and lets a smaller one through", () => {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.server.broadcast("SYMBOL_INFO" as never, { name: "EURUSD", tickValue: 1, tickSize: 0.00001 }, A);
      ctx.send("SET_TRADING_PLAN", { ...PLAN, rules: { maxRiskPerOrderPercent: 1 } }, A);
      // 1.1000 -> 1.0980 is 200 ticks: 1.0 lot risks 200 (2%), 0.5 lot risks 100 (1%).
      ctx.order(A, { volume: 1, price: 1.1, stopLoss: 1.098 });
      ctx.order(A, { volume: 0.5, price: 1.1, stopLoss: 1.098 });
      expect(ctx.replies().map((m) => m.code ?? m.type)).toEqual(["PLAN_RISK_PER_ORDER", "ACK"]);
    });

    it("lets an order through when the bridge lacks the symbol data to judge its risk", () => {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", { ...PLAN, rules: { maxRiskPerOrderPercent: 1 } }, A);
      ctx.order(A, { volume: 50, price: 1.1, stopLoss: 1.0 });
      expect(ctx.replies().map((m) => m.type)).toEqual(["ACK"]);
    });

    it("judges each leg of a Trade Copier broadcast against its own account's plan", () => {
      const ctx = makeServer({ store, connected: [A, B] });
      ctx.eaReports(10_000, 10_000, A);
      ctx.eaReports(10_000, 10_000, B);
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      vi.setSystemTime(T0 + SEC);
      ctx.eaReports(10_000, 9_700, A); // A is locked; B has no plan
      const orderId = ctx.order(undefined, {}, true);
      const replies = ctx.replies();
      expect(replies).toEqual([
        expect.objectContaining({ type: "ERROR", code: "PLAN_DAILY_LOSS", accountId: A, orderId }),
        expect.objectContaining({ type: "ACK" }),
      ]);
      expect(ctx.delivered).toEqual([expect.objectContaining({ type: "EXECUTE_ORDER", targets: [B] })]);
    });

    it("judges a broadcast REVERSE_ALL per account too", () => {
      const ctx = makeServer({ store, connected: [A, B] });
      ctx.eaReports(10_000, 10_000, A);
      ctx.eaReports(10_000, 10_000, B);
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      vi.setSystemTime(T0 + SEC);
      ctx.eaReports(10_000, 9_700, A);
      ctx.send("REVERSE_ALL", {}, undefined, true);
      expect(ctx.delivered).toEqual([expect.objectContaining({ type: "REVERSE_ALL", targets: [B] })]);
    });

    it("enforces nothing on a server with no plan store", () => {
      const ctx = makeServer();
      ctx.eaReports(10_000, 5_000);
      ctx.order(A);
      // MAX_ACCOUNT_DRAWDOWN etc. read floating P&L, not equity; no plan code appears.
      expect(ctx.replies().some((m) => m.code?.startsWith("PLAN_"))).toBe(false);
    });
  });

  describe("trades opened by hand in MT5", () => {
    const basket = (tickets: number[], extra: Record<string, unknown> = {}) => ({
      positions: tickets.map((ticket) => ({ ticket, symbol: "EURUSD", isManaged: false, magic: 0, volume: 0.1 })),
      pendingOrders: [],
      totalFloatingPnl: 0,
      ...extra,
    });

    it("records and reports one that appears during a lock", () => {
      const notify = vi.spyOn(criticalEventNotifier, "notify").mockResolvedValue();
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      ctx.server.broadcast("BASKET_STATUS" as never, basket([501]), A);
      vi.setSystemTime(T0 + SEC);
      ctx.eaReports(10_000, 9_700);
      ctx.server.broadcast("BASKET_STATUS" as never, basket([501, 777]), A);
      expect(store.state(A)?.day.breaks).toBe(1);
      expect(notify).toHaveBeenCalledWith(expect.objectContaining({ kind: "PLAN_BREAK", accountId: A, message: expect.stringContaining("#777") }));
    });

    it("ignores EA-managed positions and a truncated list", () => {
      const notify = vi.spyOn(criticalEventNotifier, "notify").mockResolvedValue();
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      ctx.server.broadcast("BASKET_STATUS" as never, basket([501]), A);
      vi.setSystemTime(T0 + SEC);
      ctx.eaReports(10_000, 9_700);
      ctx.server.broadcast("BASKET_STATUS" as never, { ...basket([501]), positions: [{ ticket: 501, isManaged: false, magic: 0 }, { ticket: 900, isManaged: true, magic: 12345 }] }, A);
      ctx.server.broadcast("BASKET_STATUS" as never, basket([501, 777], { unmanagedTruncated: true }), A);
      expect(store.state(A)?.day.breaks).toBe(0);
      expect(notify).not.toHaveBeenCalled();
    });
  });

  describe("on connect", () => {
    it("replays the current plan state to a device entitled to the account, and not to another", () => {
      const ctx = makeServer({ store });
      ctx.eaReports(10_000, 10_000);
      ctx.send("SET_TRADING_PLAN", PLAN, A);
      vi.setSystemTime(T0 + SEC);
      ctx.eaReports(10_000, 9_700);

      const connect = (deviceAccounts?: string[]) => {
        const frames: Sent[] = [];
        const socket = { readyState: 1, send: (frame: string) => frames.push(JSON.parse(frame)), on: () => undefined };
        ctx.internals.handleConnection(socket, { deviceId: "tablet", deviceAccounts });
        return frames.filter((m) => m.type === "TRADING_PLAN_STATE");
      };
      expect(connect()).toEqual([expect.objectContaining({ accountId: A, payload: expect.objectContaining({ lock: expect.objectContaining({ code: "PLAN_DAILY_LOSS" }) }) })]);
      expect(connect([A])).toHaveLength(1);
      expect(connect([B])).toEqual([]);
    });
  });
});
