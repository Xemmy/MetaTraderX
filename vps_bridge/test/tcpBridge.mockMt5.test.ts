/**
 * Integration coverage for the TCP hop of the wire protocol (tcpBridge.ts +
 * relay.ts) using MockMt5Terminal as a stand-in for a real MT5 EA -- no
 * live MT5 terminal or WSS/TLS certs required. The WSS side is faked with
 * a minimal duck-typed object (only the two methods relay.ts actually
 * calls: onMessage/broadcast) so this can run without generating test TLS
 * certificates.
 */
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { createConnection } from "node:net";

// TCP_HOST/TCP_PORT are set in vitest.config.ts's `test.env` (must be set
// before config.ts's module-level `const config = {...}` is first
// evaluated, which happens as soon as anything below is imported).
import { TcpBridgeServer } from "../src/tcp/tcpBridge";
import { wireRelay } from "../src/relay";
import type { MessageHandler, MessageMeta, WsRelayServer } from "../src/ws/wsServer";
import type { MessageType } from "../src/schemas/types";
import { MockMt5Terminal } from "./mock_mt5_server";

const PORT = Number(process.env.TCP_PORT ?? 15599);

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitFor(predicate: () => boolean, timeoutMs = 2000): Promise<void> {
  const start = Date.now();
  while (!predicate()) {
    if (Date.now() - start > timeoutMs) throw new Error("waitFor timed out");
    await sleep(5);
  }
}

interface FakeBroadcast {
  type: MessageType;
  payload: unknown;
  accountId: string;
}

function fakeWsServer() {
  let handler: MessageHandler | undefined;
  const broadcasts: FakeBroadcast[] = [];
  return {
    onMessage: (h: MessageHandler) => {
      handler = h;
    },
    broadcast: (type: MessageType, payload: unknown, accountId: string) => {
      broadcasts.push({ type, payload, accountId });
    },
    /** Test helper: simulates an already-verified, already-validated message arriving from the Android app (i.e. everything wsServer.ts's HMAC/nonce/schema checks would normally gate). */
    emitFromApp(type: MessageType, payload: unknown, meta: MessageMeta) {
      handler?.(type, payload, meta);
    },
    broadcasts,
  };
}

describe("TcpBridgeServer + relay, driven by a mocked MT5 terminal", () => {
  let bridge: TcpBridgeServer;
  let ws: ReturnType<typeof fakeWsServer>;
  const terminals: MockMt5Terminal[] = [];

  beforeEach(async () => {
    bridge = new TcpBridgeServer();
    ws = fakeWsServer();
    // fakeWsServer only implements the two methods relay.ts actually calls
    // (onMessage/broadcast) -- WsRelayServer's real shape includes private
    // fields (httpsServer, wss, ...) that a plain duck-typed test object
    // can't structurally satisfy, so the cast is necessary here.
    wireRelay(ws as unknown as WsRelayServer, bridge);
    bridge.start();
    await sleep(100);
  });

  afterEach(async () => {
    for (const t of terminals.splice(0)) t.close();
    bridge.stop();
    await sleep(100);
  });

  function terminal(opts: { accountId: string | number; broker?: string }): MockMt5Terminal {
    const t = new MockMt5Terminal({ port: PORT, ...opts });
    terminals.push(t);
    return t;
  }

  it("registers a terminal once it sends the INIT handshake", async () => {
    const t = terminal({ accountId: 12345, broker: "Exness" });
    expect(bridge.isConnected("12345")).toBe(false);

    await t.connect();
    await waitFor(() => bridge.isConnected("12345"));

    expect(bridge.listAccountIds()).toEqual(["12345"]);
  });

  it("discards messages from a socket that hasn't sent INIT yet", async () => {
    const t = terminal({ accountId: 1 });
    // Connect the raw socket without ever calling connect()'s INIT step by
    // sending a TRADE_UPDATE first -- simulate a buggy/rogue client.
    await new Promise<void>((resolve, reject) => {
      const s = createConnection({ host: "127.0.0.1", port: PORT }, () => {
        s.write(`${JSON.stringify({ type: "TRADE_UPDATE", payload: { orderId: "x" } })}\n`);
        resolve();
        s.destroy();
      });
      s.once("error", reject);
    });
    await sleep(100);
    expect(bridge.listAccountIds()).toEqual([]);
    void t; // unused directly -- kept for symmetry/teardown
  });

  it("forwards EXECUTE_ORDER to the single connected terminal and relays a simulated fill back out over WS", async () => {
    const t = terminal({ accountId: 111 });
    await t.connect();
    await waitFor(() => bridge.isConnected("111"));

    t.onMessage((msg) => {
      if (msg.type === "EXECUTE_ORDER") {
        const payload = msg.payload as { orderId: string };
        t.simulateFill(payload.orderId, { requestedPrice: 1.1, volume: 0.5, side: "BUY" });
      }
    });

    ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-1", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: false, vpsReceivedMs: Date.now() }
    );

    await t.waitForMessages(1);
    expect(t.received[0]).toMatchObject({ type: "EXECUTE_ORDER" });

    await waitFor(() => ws.broadcasts.length > 0);
    expect(ws.broadcasts[0].type).toBe("TRADE_UPDATE");
    expect(ws.broadcasts[0].accountId).toBe("111");
    expect(ws.broadcasts[0].payload).toMatchObject({ orderId: "order-1", status: "FILLED" });
  });

  it("relays a simulated broker slippage fill with the shifted price intact", async () => {
    const t = terminal({ accountId: 222 });
    await t.connect();
    await waitFor(() => bridge.isConnected("222"));

    t.onMessage((msg) => {
      if (msg.type === "EXECUTE_ORDER") {
        const payload = msg.payload as { orderId: string };
        // 3 pips of adverse slippage on a BUY -> fill price above the requested price.
        t.simulateFill(payload.orderId, { requestedPrice: 1.1, volume: 0.5, side: "BUY", slippagePips: 3, pipSize: 0.0001 });
      }
    });

    ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-2", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: false, vpsReceivedMs: Date.now() }
    );

    await waitFor(() => ws.broadcasts.length > 0);
    const payload = ws.broadcasts[0].payload as { price: number };
    expect(payload.price).toBeCloseTo(1.1003, 5);
  });

  it("relays a rejection the same way a real EA hard-rejects an invalid order", async () => {
    const t = terminal({ accountId: 333 });
    await t.connect();
    await waitFor(() => bridge.isConnected("333"));

    t.onMessage((msg) => {
      if (msg.type === "EXECUTE_ORDER") {
        const payload = msg.payload as { orderId: string };
        t.simulateRejection(payload.orderId, "missing stop loss");
      }
    });

    ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-3", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: false, vpsReceivedMs: Date.now() }
    );

    await waitFor(() => ws.broadcasts.length > 0);
    expect(ws.broadcasts[0].payload).toMatchObject({ status: "REJECTED", ticket: 0 });
  });

  it("surfaces a simulated latency spike's latencyMs on the relayed TRADE_UPDATE", async () => {
    const t = terminal({ accountId: 444 });
    await t.connect();
    await waitFor(() => bridge.isConnected("444"));

    t.onMessage((msg) => {
      if (msg.type === "EXECUTE_ORDER") {
        const payload = msg.payload as { orderId: string };
        t.simulateLatencySpike(payload.orderId, { requestedPrice: 1.1, volume: 0.5, side: "BUY", latencyMs: 4200 });
      }
    });

    ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-4", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: false, vpsReceivedMs: Date.now() }
    );

    await waitFor(() => ws.broadcasts.length > 0);
    expect(ws.broadcasts[0].payload).toMatchObject({ latencyMs: 4200 });
  });

  it("stamps t_vps_received (Phase 7) alongside the app's own t_mobile_sent envelope timestamp on the EXECUTE_ORDER delivered to the EA", async () => {
    const t = terminal({ accountId: 555 });
    await t.connect();
    await waitFor(() => bridge.isConnected("555"));

    const tMobileSentMs = Date.now() - 25; // simulates the app having sent slightly before "now"
    ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-5", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: tMobileSentMs, broadcast: false, vpsReceivedMs: Date.now() }
    );

    await t.waitForMessages(1);
    const delivered = t.received[0] as { timestamp: number; tVpsReceivedMs: number };
    expect(delivered.timestamp).toBe(tMobileSentMs);
    expect(delivered.tVpsReceivedMs).toBeGreaterThanOrEqual(tMobileSentMs);
  });

  it("passes Phase 7 execution-trace fields on a TRADE_UPDATE straight through to the WS broadcast", async () => {
    const t = terminal({ accountId: 666 });
    await t.connect();
    await waitFor(() => bridge.isConnected("666"));

    const trace = {
      tMobileSentMs: 1000,
      tVpsReceivedMs: 1010,
      tEaReceivedMs: 1015,
      tBrokerFilledMs: 1042,
      executionLatencyMs: 42,
    };
    t.onMessage((msg) => {
      if (msg.type === "EXECUTE_ORDER") {
        const payload = msg.payload as { orderId: string };
        t.simulateFill(payload.orderId, { requestedPrice: 1.1, volume: 0.5, side: "BUY", trace });
      }
    });

    ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-6", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: false, vpsReceivedMs: Date.now() }
    );

    await waitFor(() => ws.broadcasts.length > 0);
    expect(ws.broadcasts[0].payload).toMatchObject(trace);
  });

  it("Trade Copier broadcast mode fans out DEPLOY_STRATEGY_X to every connected terminal", async () => {
    const t1 = terminal({ accountId: "acct-a" });
    const t2 = terminal({ accountId: "acct-b" });
    await Promise.all([t1.connect(), t2.connect()]);
    await waitFor(() => bridge.isConnected("acct-a") && bridge.isConnected("acct-b"));

    ws.emitFromApp(
      "DEPLOY_STRATEGY_X",
      { deployId: "d1", symbol: "EURUSD", direction: "BUY", rangeStart: 1.09, rangeEnd: 1.1, gridLevels: 5, outerSL: 1.08, totalRiskPercent: 2 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: true, vpsReceivedMs: Date.now() }
    );

    await Promise.all([t1.waitForMessages(1), t2.waitForMessages(1)]);
    expect(t1.received[0].type).toBe("DEPLOY_STRATEGY_X");
    expect(t2.received[0].type).toBe("DEPLOY_STRATEGY_X");
  });

  it("with no accountId and multiple terminals connected, the command is dropped rather than guessed", async () => {
    const t1 = terminal({ accountId: "acct-c" });
    const t2 = terminal({ accountId: "acct-d" });
    await Promise.all([t1.connect(), t2.connect()]);
    await waitFor(() => bridge.isConnected("acct-c") && bridge.isConnected("acct-d"));

    ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-ambiguous", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: false, vpsReceivedMs: Date.now() }
    );

    await sleep(150);
    expect(t1.received).toHaveLength(0);
    expect(t2.received).toHaveLength(0);
  });

  it("removes a terminal from active_terminals when its socket disconnects", async () => {
    const t = terminal({ accountId: 555 });
    await t.connect();
    await waitFor(() => bridge.isConnected("555"));

    t.close();
    await waitFor(() => !bridge.isConnected("555"));
    expect(bridge.listAccountIds()).toEqual([]);
  });
});
