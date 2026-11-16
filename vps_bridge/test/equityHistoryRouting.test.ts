/**
 * GET_EQUITY_HISTORY end to end through the real WsRelayServer: ACCOUNT_INFO
 * frames arrive the way relay.ts hands them over from an EA (`broadcast`),
 * the real EquityJournal records them to a temp folder, and an HMAC-signed
 * request is answered from those files. Same harness as
 * alertRulesRouting.test.ts: only the TLS server construction is stubbed.
 */
import { EventEmitter } from "node:events";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// The server reads its TLS certificate and key at construction; there are
// none in a test. Only readFileSync is stubbed -- the journal under test
// uses fs.promises, which stays real.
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
import { EquityJournal } from "../src/persistence/equityJournal";

interface Sent {
  type: string;
  code?: string;
  accountId?: string;
  payload?: Record<string, unknown>;
}

const MIN = 60_000;
const T0 = Date.UTC(2026, 10, 16, 10, 0, 0);
const ACCOUNT = "25049779";

let nonceSeq = 0;

function makeServer(opts: { scopedTo?: string[]; journal?: EquityJournal; connected?: string[] } = {}) {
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
  server.onConnectedAccounts(() => opts.connected ?? [ACCOUNT]);
  if (opts.journal) server.attachEquityJournal(opts.journal);

  const sent: Sent[] = [];
  const socket = { readyState: 1, send: (frame: string) => sent.push(JSON.parse(frame)) };
  internals.clients.set(socket, {
    id: "client-1",
    missedHeartbeats: 0,
    deviceId: "phone",
    accounts: opts.scopedTo ? new Set(opts.scopedTo) : undefined,
  });

  const send = (payload: unknown, accountId?: string) => {
    const timestamp = Date.now();
    const nonce = `equity-test-${++nonceSeq}`;
    const signature = computeSignature(config.hmac.secret, "GET_EQUITY_HISTORY", timestamp, nonce, payload, accountId, undefined);
    const envelope = { type: "GET_EQUITY_HISTORY", timestamp, nonce, signature, payload, ...(accountId ? { accountId } : {}) };
    internals.handleMessage(socket, "client-1", Buffer.from(JSON.stringify(envelope)));
  };
  /** The replies to GET_EQUITY_HISTORY only -- the socket also receives the relayed ACCOUNT_INFO frames. */
  const answers = () => sent.filter((m) => m.type === "EQUITY_HISTORY" || m.type === "ERROR");
  const eaReports = (balance: number, equity: number, accountId = ACCOUNT) =>
    server.broadcast("ACCOUNT_INFO", { broker: "Demo", accountId, balance, equity, currency: "USD", leverage: 100, server: "Demo-1" }, accountId);
  return { server, send, answers, forwarded, eaReports };
}

describe("GET_EQUITY_HISTORY routing", () => {
  let dir: string;
  let journal: EquityJournal;

  beforeEach(() => {
    // Only the clock is faked: the journal's disk writes and vi.waitFor's
    // polling need real timers.
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(T0);
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "equity-routing-test-"));
    journal = new EquityJournal({ enabled: true, dir, intervalSec: 300 });
  });

  afterEach(() => {
    vi.useRealTimers();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("answers from what the EA reported, and never forwards the request to an EA", async () => {
    const ctx = makeServer({ journal });
    ctx.eaReports(10_000, 10_000);
    vi.setSystemTime(T0 + 1 * MIN);
    ctx.eaReports(10_000, 9_900);
    vi.setSystemTime(T0 + 5 * MIN);
    ctx.eaReports(10_050, 10_060);

    ctx.send({}, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));

    const [reply] = ctx.answers();
    expect(reply.type).toBe("EQUITY_HISTORY");
    expect(reply.accountId).toBe(ACCOUNT);
    expect(reply.payload).toEqual({
      accountId: ACCOUNT,
      currency: "USD",
      recording: true,
      intervalSec: 300,
      dayOffsetMinutes: 0,
      recordingSince: T0,
      flowsKnown: false,
      points: [
        { timestamp: T0, balance: 10_000, equity: 9_900, high: 10_000, low: 9_900 },
        { timestamp: T0 + 5 * MIN, balance: 10_050, equity: 10_060, high: 10_060, low: 10_060 },
      ],
      days: [
        { day: "2026-11-16", open: 9_900, close: 10_060, high: 10_060, low: 9_900, balanceOpen: 10_000, balanceClose: 10_050 },
      ],
      summary: {
        startEquity: 9_900,
        endEquity: 10_060,
        startBalance: 10_000,
        endBalance: 10_050,
        peakEquity: 10_060,
        maxDrawdown: { amount: 100, percent: 1, peakAt: T0, troughAt: T0 },
        currentDrawdown: { amount: 0, percent: 0, peakAt: null, troughAt: null },
      },
    });
    expect(ctx.forwarded).toEqual([]);
    // The finished interval reached the disk.
    expect(fs.readdirSync(dir)).toEqual([`${ACCOUNT}.equity-2026-11.jsonl`]);
  });

  it("resolves the single connected terminal when the request names no account", async () => {
    const ctx = makeServer({ journal });
    ctx.eaReports(500, 500);
    ctx.send({});
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    expect(ctx.answers()[0].payload).toMatchObject({ accountId: ACCOUNT, points: [expect.objectContaining({ equity: 500 })] });
  });

  it("answers with an empty history when two terminals are connected and none is named", async () => {
    const ctx = makeServer({ journal, connected: [ACCOUNT, "11112222"] });
    ctx.eaReports(500, 500);
    ctx.send({});
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    expect(ctx.answers()[0].payload).toMatchObject({ accountId: "", points: [], days: [], summary: null });
  });

  it("passes since, maxPoints and the day boundary through to the journal", async () => {
    const ctx = makeServer({ journal });
    for (let i = 0; i < 30; i++) {
      vi.setSystemTime(T0 + i * 5 * MIN);
      ctx.eaReports(1000, 1000 + i);
    }
    ctx.send({ since: T0 + 10 * 5 * MIN, maxPoints: 10, dayOffsetMinutes: 840 }, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    const payload = ctx.answers()[0].payload as { points: { equity: number }[]; days: { day: string }[]; dayOffsetMinutes: number };
    expect(payload.points).toHaveLength(10);
    expect(payload.points[payload.points.length - 1].equity).toBe(1029);
    expect(payload.dayOffsetMinutes).toBe(840);
    // UTC+14: 10:50 UTC on the 16th is already the 17th.
    expect(payload.days.map((d) => d.day)).toEqual(["2026-11-17"]);
  });

  it("says recording is off, with no history, when no journal is attached", async () => {
    const ctx = makeServer();
    ctx.eaReports(500, 500);
    ctx.send({}, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    expect(ctx.answers()[0].payload).toMatchObject({ recording: false, recordingSince: null, points: [], days: [], summary: null });
  });

  it("refuses a device scoped to another account", async () => {
    const ctx = makeServer({ journal, scopedTo: ["11112222"] });
    ctx.eaReports(500, 500);
    ctx.send({}, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    expect(ctx.answers().map((m) => m.code)).toEqual(["ACCOUNT_NOT_AUTHORIZED"]);
  });

  it("serves a device scoped to this account", async () => {
    const ctx = makeServer({ journal, scopedTo: [ACCOUNT] });
    ctx.eaReports(500, 500);
    ctx.send({}, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    expect(ctx.answers()[0].type).toBe("EQUITY_HISTORY");
  });

  it("rejects a payload outside the schema before it reaches the journal", async () => {
    const read = vi.spyOn(journal, "read");
    const ctx = makeServer({ journal });
    ctx.send({ maxPoints: 5 }, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    expect(ctx.answers()[0].type).toBe("ERROR");
    expect(read).not.toHaveBeenCalled();
  });

  it("limits how often one connection may ask", async () => {
    const ctx = makeServer({ journal });
    ctx.eaReports(500, 500);
    for (let i = 0; i < 31; i++) ctx.send({}, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(31));
    const answers = ctx.answers();
    expect(answers.filter((m) => m.type === "EQUITY_HISTORY")).toHaveLength(30);
    expect(answers.filter((m) => m.code === "EQUITY_HISTORY_UNAVAILABLE")).toHaveLength(1);
  });

  it("answers a failed read as no history instead of rejecting", async () => {
    vi.spyOn(journal, "read").mockRejectedValue(new Error("disk on fire"));
    const ctx = makeServer({ journal });
    ctx.send({}, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    expect(ctx.answers()[0].payload).toMatchObject({ accountId: ACCOUNT, recording: true, points: [], summary: null });
  });

  it("records nothing for a frame without numeric balance and equity", async () => {
    const ctx = makeServer({ journal });
    ctx.server.broadcast("ACCOUNT_INFO", { broker: "Demo", accountId: ACCOUNT, currency: "USD" }, ACCOUNT);
    ctx.send({}, ACCOUNT);
    await vi.waitFor(() => expect(ctx.answers()).toHaveLength(1));
    expect(ctx.answers()[0].payload).toMatchObject({ currency: "USD", points: [] });
  });
});
