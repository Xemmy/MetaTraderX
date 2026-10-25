/**
 * SYNC_ALERT_RULES and ALERT_FIRED through the real WsRelayServer, with
 * HMAC-signed envelopes. Same harness as terminalManagementRouting.test.ts:
 * only the TLS server construction is stubbed.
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
import type { AlertRuleStore, FiredAlert } from "../src/alerts/alertRuleStore";

interface Sent {
  type: string;
  code?: string;
  accountId?: string;
  payload?: Record<string, unknown>;
}

let nonceSeq = 0;

function makeServer(opts: { scopedTo?: string[]; store?: AlertRuleStore } = {}) {
  const server = new WsRelayServer();
  const internals = server as unknown as {
    clients: Map<unknown, { id: string; missedHeartbeats: number; deviceId: string; accounts?: ReadonlySet<string> }>;
    handleMessage(socket: unknown, clientId: string, data: Buffer): void;
  };
  const forwarded: string[] = [];
  server.onMessage((type) => {
    forwarded.push(type);
    return { delivered: true };
  });
  server.onConnectedAccounts(() => ["25049779"]);
  if (opts.store) server.attachAlertRuleStore(opts.store);

  const sent: Sent[] = [];
  const socket = { readyState: 1, send: (frame: string) => sent.push(JSON.parse(frame)) };
  internals.clients.set(socket, {
    id: "client-1",
    missedHeartbeats: 0,
    deviceId: "phone",
    accounts: opts.scopedTo ? new Set(opts.scopedTo) : undefined,
  });

  const send = (type: string, payload: unknown, accountId?: string) => {
    const timestamp = Date.now();
    const nonce = `alert-test-${++nonceSeq}`;
    const signature = computeSignature(config.hmac.secret, type, timestamp, nonce, payload, accountId, undefined);
    const envelope = { type, timestamp, nonce, signature, payload, ...(accountId ? { accountId } : {}) };
    internals.handleMessage(socket, "client-1", Buffer.from(JSON.stringify(envelope)));
  };
  return { server, sent, send, forwarded };
}

const rules = [
  { id: "r1", symbol: "XAUUSD", kind: "priceCross", direction: "up", threshold: 2400, enabled: true, oneShot: false, cooldownSeconds: 0 },
];

function fakeStore() {
  const replaceAll = vi.fn().mockReturnValue({ rules: [{ id: "r1", enabled: true }] });
  return { store: { replaceAll } as unknown as AlertRuleStore, replaceAll };
}

describe("SYNC_ALERT_RULES routing", () => {
  it("stores the snapshot and answers ALERT_RULES_STATE, never forwarding to an EA", () => {
    const fake = fakeStore();
    const ctx = makeServer({ store: fake.store });
    ctx.send("SYNC_ALERT_RULES", { rules });
    expect(fake.replaceAll).toHaveBeenCalledWith(rules);
    expect(ctx.sent).toEqual([expect.objectContaining({ type: "ALERT_RULES_STATE", payload: { rules: [{ id: "r1", enabled: true }] } })]);
    expect(ctx.forwarded).toEqual([]);
  });

  it("refuses a scoped device", () => {
    const fake = fakeStore();
    const ctx = makeServer({ scopedTo: ["25049779"], store: fake.store });
    ctx.send("SYNC_ALERT_RULES", { rules }, "25049779");
    expect(fake.replaceAll).not.toHaveBeenCalled();
    expect(ctx.sent.map((m) => m.code)).toEqual(["ALERTS_NOT_AUTHORIZED"]);
  });

  it("answers ALERTS_UNAVAILABLE when no store is attached", () => {
    const ctx = makeServer();
    ctx.send("SYNC_ALERT_RULES", { rules });
    expect(ctx.sent.map((m) => m.code)).toEqual(["ALERTS_UNAVAILABLE"]);
  });
});

describe("ALERT_FIRED broadcast", () => {
  const fired: FiredAlert = {
    rule: { ...rules[0], kind: "priceCross", direction: "up" },
    accountId: "25049779",
    message: "XAUUSD crossed above 2400.",
    firedAt: 123,
    disabled: false,
  };

  it("reaches an unrestricted device", () => {
    const ctx = makeServer();
    ctx.server.broadcastAlertFired(fired);
    expect(ctx.sent).toEqual([
      expect.objectContaining({
        type: "ALERT_FIRED",
        accountId: "25049779",
        payload: { ruleId: "r1", symbol: "XAUUSD", message: "XAUUSD crossed above 2400.", firedAt: 123, disabled: false },
      }),
    ]);
  });

  it("skips a scoped device", () => {
    const ctx = makeServer({ scopedTo: ["25049779"] });
    ctx.server.broadcastAlertFired(fired);
    expect(ctx.sent).toEqual([]);
  });
});
