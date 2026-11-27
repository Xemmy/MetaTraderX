/**
 * Zones end to end through the real WsRelayServer: capability gate, guard
 * ordering, broadcast refusal, the trading plan's per-order risk, cache and
 * replay, and the edge handling (alerts and reentry entries). Same harness as
 * tradingPlanRouting.test.ts: only TLS construction is stubbed.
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
  payload?: Record<string, unknown>;
}

const A = "25049779";
let nonceSeq = 0;

function makeServer(opts: { store?: TradingPlanStore; connected?: string[] } = {}) {
  const server = new WsRelayServer();
  const internals = server as unknown as {
    clients: Map<unknown, { id: string; missedHeartbeats: number; deviceId: string }>;
    handleMessage(socket: unknown, clientId: string, data: Buffer): void;
    handleConnection(socket: unknown, request: unknown): void;
  };
  const delivered: string[] = [];
  server.onMessage((type) => {
    delivered.push(type);
    return { delivered: true };
  });
  server.onConnectedAccounts(() => opts.connected ?? [A]);
  if (opts.store) server.attachTradingPlanStore(opts.store);
  const sent: Sent[] = [];
  const socket = { readyState: 1, send: (frame: string) => sent.push(JSON.parse(frame)) };
  internals.clients.set(socket, { id: "client-1", missedHeartbeats: 0, deviceId: "phone" });
  const send = (type: string, payload: unknown, accountId?: string, broadcast?: boolean) => {
    const timestamp = Date.now();
    const nonce = `zone-test-${++nonceSeq}`;
    const signature = computeSignature(config.hmac.secret, type, timestamp, nonce, payload, accountId, broadcast);
    const envelope = { type, timestamp, nonce, signature, payload, ...(accountId ? { accountId } : {}), ...(broadcast ? { broadcast } : {}) };
    internals.handleMessage(socket, "client-1", Buffer.from(JSON.stringify(envelope)));
  };
  const replies = () => sent.filter((m) => m.type === "ACK" || m.type === "ERROR");
  return { server, internals, send, sent, replies, delivered };
}

const ZONE = {
  zoneId: "tz-1",
  symbol: "XAUUSD",
  direction: "BUY_ZONE",
  lowerPrice: 2310,
  upperPrice: 2320,
  stopLoss: 2307.5,
  takeProfit: 2345,
  totalRiskPercent: 1,
};

const statusEntry = (over: Record<string, unknown> = {}) => ({
  zoneId: "tz-1",
  symbol: "XAUUSD",
  direction: "BUY_ZONE",
  lowerPrice: 2310,
  upperPrice: 2320,
  state: "PENDING",
  distancePips: 180,
  tranchesPlanned: 3,
  tranchesFilled: 0,
  openVolume: 0,
  stopLoss: 2307.5,
  takeProfit: 2345,
  totalRiskPercent: 1,
  floatingPnl: 0,
  alert: true,
  reentries: 2,
  reentriesUsed: 0,
  ...over,
});
const eaStatus = (ctx: ReturnType<typeof makeServer>, ...zones: Record<string, unknown>[]) =>
  ctx.server.broadcast("TRADE_ZONES_STATUS" as never, { zones, timestamp: Date.now() }, A);

describe("zone routing", () => {
  let dir: string;
  let store: TradingPlanStore;

  beforeEach(() => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "zone-routing-test-"));
    store = new TradingPlanStore(path.join(dir, "trading-plans.json"));
  });
  afterEach(async () => {
    await store.flush();
    vi.restoreAllMocks();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  describe("capability gate (fails closed)", () => {
    it("refuses DEPLOY and RESUME until the EA has sent a zones status", () => {
      const ctx = makeServer();
      ctx.send("DEPLOY_TRADE_ZONE", ZONE, A);
      ctx.send("RESUME_TRADE_ZONE", { zoneId: "tz-1" }, A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["EA_CAPABILITY_MISSING", "EA_CAPABILITY_MISSING"]);
      expect(ctx.delivered).toEqual([]);
    });

    it("lets PAUSE and REMOVE through regardless (protective)", () => {
      const ctx = makeServer();
      ctx.send("PAUSE_TRADE_ZONE", { zoneId: "tz-1" }, A);
      ctx.send("REMOVE_TRADE_ZONE", { zoneId: "tz-1" }, A);
      expect(ctx.delivered).toEqual(["PAUSE_TRADE_ZONE", "REMOVE_TRADE_ZONE"]);
    });

    it("delivers a valid deploy once the status has been seen", () => {
      const ctx = makeServer();
      eaStatus(ctx);
      ctx.send("DEPLOY_TRADE_ZONE", ZONE, A);
      expect(ctx.delivered).toEqual(["DEPLOY_TRADE_ZONE"]);
      expect(ctx.replies().map((m) => m.type)).toEqual(["ACK"]);
    });

    it("answers a disconnected terminal with the delivery error, not a capability error", () => {
      const ctx = makeServer({ connected: [] });
      ctx.send("DEPLOY_TRADE_ZONE", ZONE, A);
      expect(ctx.replies().map((m) => m.code)).not.toContain("EA_CAPABILITY_MISSING");
    });
  });

  describe("guards", () => {
    it("refuses a zone with a bad geometry as TRADE_ZONE_INVALID", () => {
      const ctx = makeServer();
      eaStatus(ctx);
      ctx.send("DEPLOY_TRADE_ZONE", { ...ZONE, stopLoss: 2315 }, A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["TRADE_ZONE_INVALID"]);
      expect(ctx.delivered).toEqual([]);
    });

    it("refuses a Buy zone the cached tick is already inside", () => {
      const ctx = makeServer();
      eaStatus(ctx);
      ctx.server.broadcast("TICK" as never, { symbol: "XAUUSD", bid: 2314, ask: 2314.2 }, A);
      ctx.send("DEPLOY_TRADE_ZONE", ZONE, A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["TRADE_ZONE_INVALID"]);
    });

    it("refuses the Trade Copier broadcast on every zone type", () => {
      const ctx = makeServer();
      eaStatus(ctx);
      ctx.send("DEPLOY_TRADE_ZONE", ZONE, A, true);
      ctx.send("PAUSE_TRADE_ZONE", { zoneId: "tz-1" }, A, true);
      expect(ctx.replies().map((m) => m.code)).toEqual(["BROADCAST_NOT_ALLOWED", "BROADCAST_NOT_ALLOWED"]);
      expect(ctx.delivered).toEqual([]);
    });

    it("applies the bridge's account-risk ceiling", () => {
      const ctx = makeServer();
      eaStatus(ctx);
      ctx.send("DEPLOY_TRADE_ZONE", { ...ZONE, totalRiskPercent: 16 }, A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["GRID_RISK_EXCEEDED"]);
    });

    it("feeds totalRiskPercent to the trading plan's per-order risk limit", () => {
      const ctx = makeServer({ store });
      ctx.server.broadcast("ACCOUNT_INFO" as never, { broker: "Demo", accountId: A, balance: 10_000, equity: 10_000, currency: "USD", leverage: 100, server: "Demo-1" }, A);
      eaStatus(ctx);
      ctx.send("SET_TRADING_PLAN", { rules: { maxRiskPerOrderPercent: 0.5 }, dayOffsetMinutes: 0, commitment: false }, A);
      ctx.send("DEPLOY_TRADE_ZONE", ZONE, A);
      const reply = ctx.replies().at(-1);
      expect(reply?.type).toBe("ERROR");
      expect(reply?.code).toMatch(/^PLAN_/);
      expect(ctx.delivered).toEqual([]);
    });

    it("applies the plan's per-order risk rule to RESUME, using the zone's reported risk", () => {
      const ctx = makeServer({ store });
      ctx.server.broadcast("ACCOUNT_INFO" as never, { broker: "Demo", accountId: A, balance: 10_000, equity: 10_000, currency: "USD", leverage: 100, server: "Demo-1" }, A);
      eaStatus(ctx, statusEntry({ state: "PAUSED", totalRiskPercent: 1 }));
      ctx.send("SET_TRADING_PLAN", { rules: { maxRiskPerOrderPercent: 0.5 }, dayOffsetMinutes: 0, commitment: false }, A);
      ctx.send("RESUME_TRADE_ZONE", { zoneId: "tz-1" }, A);
      expect(ctx.replies().at(-1)?.code).toMatch(/^PLAN_/);
      expect(ctx.delivered).toEqual([]);
    });

    it("counts a delivered deploy as one entry for the plan, and never counts RESUME", () => {
      const ctx = makeServer({ store });
      ctx.server.broadcast("ACCOUNT_INFO" as never, { broker: "Demo", accountId: A, balance: 10_000, equity: 10_000, currency: "USD", leverage: 100, server: "Demo-1" }, A);
      eaStatus(ctx);
      const noteEntry = vi.spyOn(store, "noteEntry");
      ctx.send("DEPLOY_TRADE_ZONE", ZONE, A);
      expect(noteEntry).toHaveBeenCalledTimes(1);
      ctx.send("RESUME_TRADE_ZONE", { zoneId: "tz-1" }, A);
      expect(noteEntry).toHaveBeenCalledTimes(1);
    });
  });

  describe("status cache, replay and edges", () => {
    it("replays the cached status to a newly connecting client", () => {
      const ctx = makeServer();
      eaStatus(ctx, statusEntry());
      const frames: Sent[] = [];
      const socket = { readyState: 1, send: (f: string) => frames.push(JSON.parse(f)), on: () => undefined };
      ctx.internals.handleConnection(socket, { deviceId: "tablet" });
      const replay = frames.filter((m) => m.type === "TRADE_ZONES_STATUS");
      expect(replay).toHaveLength(1);
      expect(replay[0].accountId).toBe(A);
    });

    it("forgets the capability when the terminal disconnects", () => {
      const ctx = makeServer();
      eaStatus(ctx);
      ctx.server.clearAccountReplayCaches(A);
      ctx.send("DEPLOY_TRADE_ZONE", ZONE, A);
      expect(ctx.replies().map((m) => m.code)).toEqual(["EA_CAPABILITY_MISSING"]);
    });

    it("alerts on the edge into APPROACHING, not on the first frame and not on a reconnect", () => {
      const notify = vi.spyOn(criticalEventNotifier, "notify").mockResolvedValue(undefined);
      const ctx = makeServer();
      eaStatus(ctx, statusEntry({ state: "APPROACHING" }));
      expect(notify).not.toHaveBeenCalled();
      eaStatus(ctx, statusEntry({ state: "PENDING" }));
      eaStatus(ctx, statusEntry({ state: "APPROACHING" }));
      expect(notify).toHaveBeenCalledTimes(1);
      expect(notify.mock.calls[0][0]).toMatchObject({ kind: "TRADE_ZONE", accountId: A, dedupeKey: `${A}:TRADE_ZONE:tz-1:APPROACHING` });
      // A reconnect clears the replay caches but must not re-page the same state.
      ctx.server.clearAccountReplayCaches(A);
      eaStatus(ctx, statusEntry({ state: "APPROACHING" }));
      expect(notify).toHaveBeenCalledTimes(1);
    });

    it("never alerts for a zone with the alert off", () => {
      const notify = vi.spyOn(criticalEventNotifier, "notify").mockResolvedValue(undefined);
      const ctx = makeServer();
      eaStatus(ctx, statusEntry({ alert: false }));
      eaStatus(ctx, statusEntry({ alert: false, state: "ACTIVE" }));
      expect(notify).not.toHaveBeenCalled();
    });

    it("counts each reentry as a new entry for the plan", () => {
      const ctx = makeServer({ store });
      const noteEntry = vi.spyOn(store, "noteEntry");
      eaStatus(ctx, statusEntry({ state: "ACTIVE", reentriesUsed: 0 }));
      eaStatus(ctx, statusEntry({ state: "PENDING", reentriesUsed: 1 }));
      eaStatus(ctx, statusEntry({ state: "PENDING", reentriesUsed: 1 }));
      expect(noteEntry).toHaveBeenCalledTimes(1);
    });
  });
});
