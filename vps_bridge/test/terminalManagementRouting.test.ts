/**
 * ADD_ACCOUNT / RESTART_TERMINAL / LIST_MANAGED_TERMINALS through the real
 * WsRelayServer.handleMessage, with HMAC-signed envelopes and a fake
 * provisioner. Same harness as tradeCopierGuards.test.ts: only the TLS server
 * construction is stubbed.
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
import { ProvisioningError, type TerminalProvisioner } from "../src/terminals/terminalProvisioner";
import type { ManagedTerminalPayload } from "../src/schemas/types";

interface Sent {
  type: string;
  code?: string;
  detail?: string;
  ackType?: string;
  accountId?: string;
  payload?: Record<string, unknown>;
}

let nonceSeq = 0;

function makeFakeProvisioner(addResult: () => Promise<void> = async () => undefined) {
  let statusListener: ((s: ManagedTerminalPayload) => void) | undefined;
  const calls: { op: string; args: unknown[] }[] = [];
  const fake = {
    onStatus: (listener: (s: ManagedTerminalPayload) => void) => {
      statusListener = listener;
    },
    list: () => ({ available: true, maxTerminals: 10, terminals: [] }),
    addAccount: (...args: unknown[]) => {
      calls.push({ op: "add", args });
      return addResult();
    },
    restart: (...args: unknown[]) => {
      calls.push({ op: "restart", args });
      return Promise.resolve();
    },
    standby: (...args: unknown[]) => {
      calls.push({ op: "standby", args });
      return Promise.resolve();
    },
    wake: (...args: unknown[]) => {
      calls.push({ op: "wake", args });
      return Promise.resolve();
    },
    remove: (...args: unknown[]) => {
      calls.push({ op: "remove", args });
      return Promise.resolve();
    },
  };
  return {
    provisioner: fake as unknown as TerminalProvisioner,
    calls,
    pushStatus: (s: ManagedTerminalPayload) => statusListener?.(s),
  };
}

function makeServer(opts: { scopedTo?: string[]; provisioner?: TerminalProvisioner } = {}) {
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
  if (opts.provisioner) server.attachTerminalProvisioner(opts.provisioner);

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
    const nonce = `terminal-test-${++nonceSeq}`;
    const signature = computeSignature(config.hmac.secret, type, timestamp, nonce, payload, accountId, undefined);
    const envelope = { type, timestamp, nonce, signature, payload, ...(accountId ? { accountId } : {}) };
    internals.handleMessage(socket, "client-1", Buffer.from(JSON.stringify(envelope)));
  };
  return { sent, send, forwarded };
}

const add = { login: "777", server: "Exness-MT5Real8", password: "hunter2-pass", preset: "Standard_Account" };
const flush = () => new Promise((resolve) => setImmediate(resolve));

describe("terminal management routing", () => {
  it("answers LIST_MANAGED_TERMINALS with available:false when no provisioner is attached", () => {
    const ctx = makeServer();
    ctx.send("LIST_MANAGED_TERMINALS", {});
    expect(ctx.sent).toHaveLength(1);
    expect(ctx.sent[0]).toMatchObject({ type: "MANAGED_TERMINALS", payload: { available: false } });
    expect(ctx.forwarded).toEqual([]);
  });

  it("acks ADD_ACCOUNT with the login, and never forwards it to an EA", async () => {
    const fake = makeFakeProvisioner();
    const ctx = makeServer({ provisioner: fake.provisioner });
    ctx.send("ADD_ACCOUNT", add);
    await flush();
    expect(fake.calls).toEqual([{ op: "add", args: [add] }]);
    expect(ctx.sent).toEqual([expect.objectContaining({ type: "ACK", ackType: "ADD_ACCOUNT", accountId: "777" })]);
    expect(ctx.forwarded).toEqual([]);
  });

  it("routes STOP/START/DELETE_TERMINAL to the provisioner and acks with the login", async () => {
    const fake = makeFakeProvisioner();
    const ctx = makeServer({ provisioner: fake.provisioner });
    ctx.send("STOP_TERMINAL", { login: "777" });
    ctx.send("START_TERMINAL", { login: "777" });
    ctx.send("DELETE_TERMINAL", { login: "777" });
    await flush();
    expect(fake.calls.map((c) => c.op)).toEqual(["standby", "wake", "remove"]);
    expect(ctx.sent.map((m) => m.ackType)).toEqual(["STOP_TERMINAL", "START_TERMINAL", "DELETE_TERMINAL"]);
    expect(ctx.forwarded).toEqual([]);
  });

  it("refuses every terminal command from a scoped device, even for an account in its scope", async () => {
    const fake = makeFakeProvisioner();
    const ctx = makeServer({ scopedTo: ["777"], provisioner: fake.provisioner });
    ctx.send("ADD_ACCOUNT", add, "777");
    ctx.send("RESTART_TERMINAL", { login: "777" }, "777");
    ctx.send("LIST_MANAGED_TERMINALS", {}, "777");
    ctx.send("STOP_TERMINAL", { login: "777" }, "777");
    await flush();
    expect(fake.calls).toEqual([]);
    expect(ctx.sent.map((m) => m.code)).toEqual([
      "TERMINAL_MANAGEMENT_NOT_AUTHORIZED",
      "TERMINAL_MANAGEMENT_NOT_AUTHORIZED",
      "TERMINAL_MANAGEMENT_NOT_AUTHORIZED",
      "TERMINAL_MANAGEMENT_NOT_AUTHORIZED",
    ]);
  });

  it("reports a provisioner refusal as an ERROR with its own code, without the password", async () => {
    const fake = makeFakeProvisioner(() =>
      Promise.reject(new ProvisioningError("ACCOUNT_ALREADY_MANAGED", "Account 777 is already set up"))
    );
    const ctx = makeServer({ provisioner: fake.provisioner });
    ctx.send("ADD_ACCOUNT", add);
    await flush();
    expect(ctx.sent).toEqual([
      expect.objectContaining({ type: "ERROR", code: "ACCOUNT_ALREADY_MANAGED", accountId: "777" }),
    ]);
    expect(JSON.stringify(ctx.sent)).not.toContain(add.password);
  });

  it("refuses ADD_ACCOUNT with PROVISIONING_UNAVAILABLE when no provisioner is attached", () => {
    const ctx = makeServer();
    ctx.send("ADD_ACCOUNT", add);
    expect(ctx.sent[0]).toMatchObject({ type: "ERROR", code: "PROVISIONING_UNAVAILABLE" });
  });

  it("rate-limits ADD/RESTART per connection", async () => {
    const fake = makeFakeProvisioner();
    const ctx = makeServer({ provisioner: fake.provisioner });
    const limit = config.terminals.maxRequestsPerMinutePerConnection;
    for (let i = 0; i <= limit; i++) ctx.send("RESTART_TERMINAL", { login: "777" });
    await flush();
    expect(fake.calls).toHaveLength(limit);
    expect(ctx.sent.filter((m) => m.code === "TERMINAL_RATE_LIMITED")).toHaveLength(1);
  });

  it("pushes TERMINAL_STATUS only to unrestricted devices", () => {
    const fake = makeFakeProvisioner();
    const unrestricted = makeServer({ provisioner: fake.provisioner });
    const status: ManagedTerminalPayload = {
      login: "777",
      server: "Exness-MT5Real8",
      preset: "Standard_Account",
      state: "running",
      addedAt: 1,
    };
    fake.pushStatus(status);
    expect(unrestricted.sent).toEqual([expect.objectContaining({ type: "TERMINAL_STATUS", payload: status })]);

    const scopedFake = makeFakeProvisioner();
    const scoped = makeServer({ scopedTo: ["777"], provisioner: scopedFake.provisioner });
    scopedFake.pushStatus(status);
    expect(scoped.sent).toEqual([]);
  });
});
