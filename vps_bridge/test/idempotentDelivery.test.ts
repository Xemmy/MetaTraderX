/**
 * Single-execution guard for the app's offline command queue, through the
 * real WsRelayServer with HMAC-signed envelopes (same harness as
 * alertRulesRouting.test.ts). A retransmission re-signs with a fresh
 * timestamp/nonce but keeps the same msgId.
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
  ackType?: string;
  msgId?: string;
  duplicate?: boolean;
}

let nonceSeq = 0;

function makeServer() {
  const server = new WsRelayServer();
  const internals = server as unknown as {
    clients: Map<unknown, { id: string; missedHeartbeats: number; deviceId: string }>;
    handleMessage(socket: unknown, clientId: string, data: Buffer): void;
  };
  const forwarded: string[] = [];
  let delivered = true;
  server.onMessage((type) => {
    forwarded.push(type);
    return delivered ? { delivered: true } : { delivered: false, reason: "no terminal" };
  });
  server.onConnectedAccounts(() => ["25049779"]);

  const sockets = new Map<string, { sent: Sent[]; socket: unknown }>();
  const socketFor = (deviceId: string) => {
    let entry = sockets.get(deviceId);
    if (!entry) {
      const sent: Sent[] = [];
      const socket = { readyState: 1, send: (frame: string) => sent.push(JSON.parse(frame)) };
      internals.clients.set(socket, { id: `client-${deviceId}`, missedHeartbeats: 0, deviceId });
      entry = { sent, socket };
      sockets.set(deviceId, entry);
    }
    return entry;
  };

  const send = (type: string, payload: unknown, opts: { msgId?: string; deviceId?: string; tamperMsgId?: string } = {}) => {
    const { socket } = socketFor(opts.deviceId ?? "phone");
    const timestamp = Date.now();
    const nonce = `idem-test-${++nonceSeq}`;
    const signature = computeSignature(config.hmac.secret, type, timestamp, nonce, payload, undefined, undefined, opts.msgId);
    const msgId = opts.tamperMsgId ?? opts.msgId;
    const envelope = { type, timestamp, nonce, signature, payload, ...(msgId ? { msgId } : {}) };
    internals.handleMessage(socket, `client-${opts.deviceId ?? "phone"}`, Buffer.from(JSON.stringify(envelope)));
  };
  return {
    send,
    forwarded,
    sent: (deviceId = "phone") => socketFor(deviceId).sent,
    setDelivered: (value: boolean) => {
      delivered = value;
    },
  };
}

const TYPE = "DISABLE_AUTO_STRATEGY";

describe("msgId single-execution guard", () => {
  it("executes once and replays the original ACK for a re-signed retransmission", () => {
    const ctx = makeServer();
    ctx.send(TYPE, {}, { msgId: "queue-msg-0001" });
    ctx.send(TYPE, {}, { msgId: "queue-msg-0001" });

    expect(ctx.forwarded).toEqual([TYPE]);
    expect(ctx.sent()).toEqual([
      expect.objectContaining({ type: "ACK", ackType: TYPE, msgId: "queue-msg-0001" }),
      expect.objectContaining({ type: "ACK", ackType: TYPE, msgId: "queue-msg-0001", duplicate: true }),
    ]);
    expect(ctx.sent()[0].duplicate).toBeUndefined();
  });

  it("executes distinct msgIds independently", () => {
    const ctx = makeServer();
    ctx.send(TYPE, {}, { msgId: "queue-msg-0001" });
    ctx.send(TYPE, {}, { msgId: "queue-msg-0002" });
    expect(ctx.forwarded).toEqual([TYPE, TYPE]);
  });

  it("never caches a rejection: a retry after ERROR is re-evaluated", () => {
    const ctx = makeServer();
    ctx.setDelivered(false);
    ctx.send(TYPE, {}, { msgId: "queue-msg-0003" });
    expect(ctx.sent()).toEqual([expect.objectContaining({ type: "ERROR", code: "TERMINAL_NOT_CONNECTED", msgId: "queue-msg-0003" })]);

    ctx.setDelivered(true);
    ctx.send(TYPE, {}, { msgId: "queue-msg-0003" });
    expect(ctx.forwarded).toEqual([TYPE, TYPE]);
    expect(ctx.sent()[1]).toEqual(expect.objectContaining({ type: "ACK", msgId: "queue-msg-0003" }));
    expect(ctx.sent()[1].duplicate).toBeUndefined();
  });

  it("scopes msgIds per device", () => {
    const ctx = makeServer();
    ctx.send(TYPE, {}, { msgId: "queue-msg-0004", deviceId: "phone-a" });
    ctx.send(TYPE, {}, { msgId: "queue-msg-0004", deviceId: "phone-b" });
    expect(ctx.forwarded).toEqual([TYPE, TYPE]);
  });

  it("rejects a swapped msgId as a signature mismatch (msgId is signed)", () => {
    const ctx = makeServer();
    ctx.send(TYPE, {}, { msgId: "queue-msg-0005" });
    ctx.send(TYPE, {}, { msgId: "queue-msg-0006", tamperMsgId: "queue-msg-0005" });
    expect(ctx.forwarded).toEqual([TYPE]);
    expect(ctx.sent()[1]).toEqual(expect.objectContaining({ type: "ERROR", code: "SIGNATURE_INVALID" }));
  });

  it("leaves envelopes without msgId unchanged (no msgId echoed, no dedup)", () => {
    const ctx = makeServer();
    ctx.send(TYPE, {});
    ctx.send(TYPE, {});
    expect(ctx.forwarded).toEqual([TYPE, TYPE]);
    expect(ctx.sent().every((m) => m.msgId === undefined)).toBe(true);
  });
});
