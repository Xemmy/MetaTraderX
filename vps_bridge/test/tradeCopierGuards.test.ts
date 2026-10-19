/**
 * Trade Copier broadcast mode must run the same pre-trade guards a
 * single-account command does, once per connected terminal, and deliver only
 * to the terminals that pass. It used to skip every guard (guardAccountId was
 * left undefined and each guard fails open).
 *
 * Drives the real WsRelayServer.handleMessage with HMAC-signed envelopes; only
 * the TLS server construction is stubbed so no certs are needed.
 */
import { EventEmitter } from "node:events";
import { beforeEach, describe, expect, it, vi } from "vitest";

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
import { WsRelayServer, type MessageMeta } from "../src/ws/wsServer";

interface Sent {
  type: string;
  code?: string;
  accountId?: string;
  orderId?: string;
}

let nonceSeq = 0;

function makeServer(accounts: string[]) {
  const server = new WsRelayServer();
  const internals = server as unknown as {
    lastBalanceByAccount: Map<string, number>;
    lastFloatingPnlByAccount: Map<string, number>;
    handleMessage(socket: unknown, clientId: string, data: Buffer): void;
  };
  server.onConnectedAccounts(() => accounts);
  const metas: MessageMeta[] = [];
  const payloads: unknown[] = [];
  server.onMessage((_type, payload, meta) => {
    metas.push(meta);
    payloads.push(payload);
    return { delivered: true };
  });
  const sent: Sent[] = [];
  // readyState 1 === WebSocket.OPEN
  const socket = { readyState: 1, send: (frame: string) => sent.push(JSON.parse(frame)) };

  const send = (type: string, payload: unknown, opts: { accountId?: string; broadcast?: boolean } = {}) => {
    const timestamp = Date.now();
    const nonce = `copier-test-${++nonceSeq}`;
    const signature = computeSignature(config.hmac.secret, type, timestamp, nonce, payload, opts.accountId, opts.broadcast);
    const envelope = { type, timestamp, nonce, signature, payload, ...opts };
    internals.handleMessage(socket, "client-1", Buffer.from(JSON.stringify(envelope)));
  };
  return { internals, metas, payloads, sent, send };
}

const order = { orderId: "o-1", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 };

describe("Trade Copier broadcast pre-trade guards", () => {
  let ctx: ReturnType<typeof makeServer>;

  beforeEach(() => {
    ctx = makeServer(["acct-a", "acct-b"]);
    ctx.internals.lastBalanceByAccount.set("acct-a", 1000);
    ctx.internals.lastBalanceByAccount.set("acct-b", 1000);
  });

  it("delivers a broadcast to every terminal when all guards pass", () => {
    ctx.send("EXECUTE_ORDER", order, { broadcast: true });

    expect(ctx.metas).toHaveLength(1);
    expect(ctx.metas[0].deliveryTargets).toEqual(["acct-a", "acct-b"]);
    expect(ctx.sent.filter((m) => m.type === "ERROR")).toEqual([]);
    expect(ctx.sent.some((m) => m.type === "ACK")).toBe(true);
  });

  it("skips only the terminal whose drawdown guard trips, and tags its ERROR with that account", () => {
    // MAX_DRAWDOWN_PERCENT is 5 in vitest.config.ts: -400 on 1000 is 40%.
    ctx.internals.lastFloatingPnlByAccount.set("acct-a", -400);
    ctx.internals.lastFloatingPnlByAccount.set("acct-b", 0);

    ctx.send("EXECUTE_ORDER", order, { broadcast: true });

    expect(ctx.metas).toHaveLength(1);
    expect(ctx.metas[0].deliveryTargets).toEqual(["acct-b"]);
    const errors = ctx.sent.filter((m) => m.type === "ERROR");
    expect(errors).toHaveLength(1);
    expect(errors[0]).toMatchObject({ code: "DRAWDOWN_LIMIT_EXCEEDED", accountId: "acct-a", orderId: "o-1" });
  });

  it("delivers to nobody when every terminal's guard trips", () => {
    ctx.internals.lastFloatingPnlByAccount.set("acct-a", -400);
    ctx.internals.lastFloatingPnlByAccount.set("acct-b", -400);

    ctx.send("EXECUTE_ORDER", order, { broadcast: true });

    expect(ctx.metas).toHaveLength(0);
    const errors = ctx.sent.filter((m) => m.type === "ERROR");
    expect(errors.map((e) => e.accountId).sort()).toEqual(["acct-a", "acct-b"]);
    expect(ctx.sent.some((m) => m.type === "ACK")).toBe(false);
  });

  it("hands each terminal its own copy of a broadcast deploy payload", () => {
    const deploy = {
      deployId: "d-1",
      symbol: "EURUSD",
      direction: "BUY",
      rangeStart: 1.09,
      rangeEnd: 1.1,
      gridLevels: 5,
      outerSL: 1.08,
      totalRiskPercent: 2,
    };
    ctx.send("DEPLOY_STRATEGY_X", deploy, { broadcast: true });

    expect(ctx.metas[0].deliveryTargets).toEqual(["acct-a", "acct-b"]);
    expect(ctx.metas[0].payloadByAccount?.get("acct-a")).toMatchObject({ deployId: "d-1" });
    // Per-account copies, not one shared (mutable) object.
    expect(ctx.metas[0].payloadByAccount?.get("acct-a")).not.toBe(ctx.metas[0].payloadByAccount?.get("acct-b"));
  });

  it("still guards a single-account command exactly as before", () => {
    ctx.internals.lastFloatingPnlByAccount.set("acct-a", -400);

    ctx.send("EXECUTE_ORDER", order, { accountId: "acct-a" });

    expect(ctx.metas).toHaveLength(0);
    expect(ctx.sent.find((m) => m.type === "ERROR")).toMatchObject({
      code: "DRAWDOWN_LIMIT_EXCEEDED",
      accountId: "acct-a",
    });
  });
});
