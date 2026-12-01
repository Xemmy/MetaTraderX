/**
 * Half/Full fixed-lot grids through the real WsRelayServer: the tier pairing
 * runs before the market guards, a tier skips the bridge-wide grid cap, and a
 * tiered grid can't be copied to every account. Same harness as
 * tradeZoneRouting.test.ts: only TLS construction is stubbed.
 */
import { EventEmitter } from "node:events";
import { describe, expect, it, vi } from "vitest";

vi.mock("node:fs", async (importOriginal) => ({
  ...(await importOriginal<typeof import("node:fs")>()),
  readFileSync: () => "",
}));
vi.mock("node:https", async (importOriginal) => ({
  ...(await importOriginal<typeof import("node:https")>()),
  createServer: () => new EventEmitter(),
}));

import { config } from "../src/config";
import { computeSignature } from "../src/security/hmac";
import { WsRelayServer } from "../src/ws/wsServer";

interface Sent {
  type: string;
  code?: string;
  detail?: string;
}

const A = "25049779";
let nonceSeq = 0;

function makeServer() {
  const server = new WsRelayServer();
  const internals = server as unknown as {
    clients: Map<unknown, { id: string; missedHeartbeats: number; deviceId: string }>;
    handleMessage(socket: unknown, clientId: string, data: Buffer): void;
  };
  const delivered: string[] = [];
  server.onMessage((type) => {
    delivered.push(type);
    return { delivered: true };
  });
  server.onConnectedAccounts(() => [A]);
  const sent: Sent[] = [];
  const socket = { readyState: 1, send: (frame: string) => sent.push(JSON.parse(frame)) };
  internals.clients.set(socket, { id: "client-1", missedHeartbeats: 0, deviceId: "phone" });
  const send = (type: string, payload: unknown, accountId?: string, broadcast?: boolean) => {
    const timestamp = Date.now();
    const nonce = `grid-tier-test-${++nonceSeq}`;
    const signature = computeSignature(config.hmac.secret, type, timestamp, nonce, payload, accountId, broadcast);
    const envelope = { type, timestamp, nonce, signature, payload, ...(accountId ? { accountId } : {}), ...(broadcast ? { broadcast } : {}) };
    internals.handleMessage(socket, "client-1", Buffer.from(JSON.stringify(envelope)));
  };
  const replies = () => sent.filter((m) => m.type === "ACK" || m.type === "ERROR");
  return { send, replies, delivered };
}

const HALF_GRID = {
  deployId: "d-half",
  symbol: "XAUUSD",
  direction: "BUY",
  rangeStart: 3602,
  rangeEnd: 3607,
  gridLevels: 9,
  outerSL: 3594,
  totalRiskPercent: 50,
  lotPerLevel: 0.05,
  tpParts: 4,
  riskTier: "HALF",
  tp1: 3612,
  tp2: 3620,
  tp3: 3630,
};

describe("tiered grid routing", () => {
  it("delivers a Half grid although it is far over the bridge-wide grid cap", () => {
    expect(config.risk.maxGridRiskPercent).toBeLessThan(50);
    const ctx = makeServer();
    ctx.send("DEPLOY_STRATEGY_X", HALF_GRID, A);
    expect(ctx.delivered).toEqual(["DEPLOY_STRATEGY_X"]);
    expect(ctx.replies().map((m) => m.type)).toEqual(["ACK"]);
  });

  it("refuses a Half grid sent at 100%", () => {
    const ctx = makeServer();
    ctx.send("DEPLOY_STRATEGY_X", { ...HALF_GRID, totalRiskPercent: 100 }, A);
    expect(ctx.delivered).toEqual([]);
    expect(ctx.replies().map((m) => m.code)).toEqual(["GRID_RISK_EXCEEDED"]);
  });

  it("refuses an untiered grid over 20%", () => {
    const ctx = makeServer();
    const { riskTier: _tier, ...untiered } = HALF_GRID;
    ctx.send("DEPLOY_STRATEGY_X", { ...untiered, totalRiskPercent: 25 }, A);
    expect(ctx.delivered).toEqual([]);
    expect(ctx.replies().map((m) => m.code)).toEqual(["GRID_RISK_EXCEEDED"]);
  });

  it("refuses a tier without a fixed lot", () => {
    const ctx = makeServer();
    const { lotPerLevel: _lot, ...noLot } = HALF_GRID;
    ctx.send("DEPLOY_STRATEGY_X", noLot, A);
    expect(ctx.delivered).toEqual([]);
    expect(ctx.replies().map((m) => m.code)).toEqual(["INVALID_PAYLOAD"]);
  });

  it("refuses to copy a tiered grid to every account", () => {
    const ctx = makeServer();
    ctx.send("DEPLOY_STRATEGY_X", HALF_GRID, undefined, true);
    expect(ctx.delivered).toEqual([]);
    expect(ctx.replies().map((m) => m.code)).toEqual(["BROADCAST_NOT_ALLOWED"]);
  });

  it("still applies the bridge-wide cap to an untiered fixed-lot grid", () => {
    const ctx = makeServer();
    const { riskTier: _tier, ...untiered } = HALF_GRID;
    ctx.send("DEPLOY_STRATEGY_X", { ...untiered, totalRiskPercent: config.risk.maxGridRiskPercent + 1 }, A);
    expect(ctx.delivered).toEqual([]);
    expect(ctx.replies().map((m) => m.code)).toEqual(["GRID_RISK_EXCEEDED"]);
  });
});
