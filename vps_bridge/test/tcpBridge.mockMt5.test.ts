/**
 * Integration coverage for the TCP hop of the wire protocol (tcpBridge.ts +
 * relay.ts) using MockMt5Terminal as a stand-in for a real MT5 EA -- no
 * live MT5 terminal or WSS/TLS certs required. The WSS side is faked with
 * a minimal duck-typed object (only the methods relay.ts actually calls:
 * onMessage/onSymbolRefreshRequest/broadcast) so this can run without
 * generating test TLS certificates.
 */
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { createConnection } from "node:net";

// TCP_HOST/TCP_PORT are set in vitest.config.ts's `test.env` (must be set
// before config.ts's module-level `const config = {...}` is first
// evaluated, which happens as soon as anything below is imported).
import { hasLoggedInAccount, TcpBridgeServer } from "../src/tcp/tcpBridge";
import { wireRelay } from "../src/relay";
import type {
  ConnectedAccountsProvider,
  DeliveryResult,
  MessageHandler,
  MessageMeta,
  SymbolRefreshRequester,
  WsRelayServer,
} from "../src/ws/wsServer";
import type { MessageType } from "../src/schemas/types";
import { symbolCatalog } from "../src/utils/symbolMapper";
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
  let symbolRefreshHandler: SymbolRefreshRequester | undefined;
  let connectedAccountsProvider: ConnectedAccountsProvider | undefined;
  const broadcasts: FakeBroadcast[] = [];
  const clearedEaConfigFor: string[] = [];
  const clearedReplayCachesFor: string[] = [];
  return {
    onMessage: (h: MessageHandler) => {
      handler = h;
    },
    clearEaConfig: (accountId: string) => {
      clearedEaConfigFor.push(accountId);
    },
    clearAccountReplayCaches: (accountId: string) => {
      clearedReplayCachesFor.push(accountId);
    },
    onSymbolRefreshRequest: (h: SymbolRefreshRequester) => {
      symbolRefreshHandler = h;
    },
    onConnectedAccounts: (p: ConnectedAccountsProvider) => {
      connectedAccountsProvider = p;
    },
    /** Test helper: the terminal list the real WsRelayServer would resolve an omitted accountId against. */
    connectedAccounts(): string[] {
      return connectedAccountsProvider?.() ?? [];
    },
    broadcast: (type: MessageType, payload: unknown, accountId: string) => {
      broadcasts.push({ type, payload, accountId });
    },
    /**
     * Test helper: simulates an already-verified, already-validated message
     * arriving from the Android app (i.e. everything wsServer.ts's HMAC/
     * nonce/schema checks would normally gate).
     *
     * Returns relay.ts's delivery verdict, which the real wsServer uses to
     * decide between an ACK and a TERMINAL_NOT_CONNECTED error.
     */
    emitFromApp(type: MessageType, payload: unknown, meta: MessageMeta): DeliveryResult | undefined {
      return handler?.(type, payload, meta);
    },
    /** Test helper: simulates wsServer finding no cached Market Watch for an account when the app opens its symbol picker (Dynamic Symbol Synchronization). */
    emitSymbolRefreshRequest(accountId: string | undefined) {
      symbolRefreshHandler?.(accountId);
    },
    broadcasts,
    /** Accounts whose cached EA_CONFIG the relay dropped on terminal disconnect. */
    clearedEaConfigFor,
    /** Accounts whose replayed state frames (ACCOUNT_INFO, BASKET_STATUS ...) the relay dropped on disconnect. */
    clearedReplayCachesFor,
  };
}

describe("TcpBridgeServer + relay, driven by a mocked MT5 terminal", () => {
  let bridge: TcpBridgeServer;
  let ws: ReturnType<typeof fakeWsServer>;
  const terminals: MockMt5Terminal[] = [];

  beforeEach(async () => {
    bridge = new TcpBridgeServer();
    ws = fakeWsServer();
    // fakeWsServer only implements the methods relay.ts actually calls
    // (onMessage/onSymbolRefreshRequest/broadcast/clearEaConfig) -- WsRelayServer's real shape includes private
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

  it("Trade Copier broadcast delivers only to the guard-approved terminals, using each one's own payload", async () => {
    const t1 = terminal({ accountId: "acct-g1" });
    const t2 = terminal({ accountId: "acct-g2" });
    await Promise.all([t1.connect(), t2.connect()]);
    await waitFor(() => bridge.isConnected("acct-g1") && bridge.isConnected("acct-g2"));

    const payload = { deployId: "d2", symbol: "EURUSD", direction: "BUY", rangeStart: 1.09, rangeEnd: 1.1, gridLevels: 5, outerSL: 1.08, totalRiskPercent: 2 };
    const result = ws.emitFromApp("DEPLOY_STRATEGY_X", payload, {
      clientId: "client-1",
      timestamp: Date.now(),
      broadcast: true,
      vpsReceivedMs: Date.now(),
      deliveryTargets: ["acct-g2"],
      payloadByAccount: new Map([["acct-g2", { ...payload, is_dormant: true }]]),
    });

    expect(result).toEqual({ delivered: true });
    await t2.waitForMessages(1);
    expect(t2.received[0].payload).toMatchObject({ deployId: "d2", is_dormant: true });
    await sleep(100);
    expect(t1.received).toHaveLength(0);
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

  // Delivery reporting (wsServer ACKs on this verdict rather than ahead of it).
  it("reports an undelivered command instead of letting it pass as accepted", async () => {
    // No terminal has ever connected: relay has nowhere to route this.
    const verdict = ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-nowhere", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: false, vpsReceivedMs: Date.now() }
    );

    // The app renders an ACK as "order accepted", so a command that reached
    // no terminal must not come back as delivered.
    expect(verdict?.delivered).toBe(false);
    expect(verdict?.reason).toMatch(/not connected|No MT5 terminal/i);
  });

  it("reports delivered once a terminal is actually there to receive it", async () => {
    const t = terminal({ accountId: "acct-live" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-live"));

    const verdict = ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-live", symbol: "EURUSD", side: "BUY", volume: 1, stopLoss: 1.09 },
      { clientId: "client-1", timestamp: Date.now(), accountId: "acct-live", broadcast: false, vpsReceivedMs: Date.now() }
    );

    expect(verdict?.delivered).toBe(true);
    await waitFor(() => t.received.length === 1);
  });

  it("reports a Trade Copier broadcast that reached nobody as undelivered", async () => {
    const verdict = ws.emitFromApp(
      "DEPLOY_STRATEGY_X",
      { deployId: "deploy-nowhere", symbol: "XAUUSD" },
      { clientId: "client-1", timestamp: Date.now(), broadcast: true, vpsReceivedMs: Date.now() }
    );

    // Asking for an order on every terminal and getting it on none is a
    // failed command, not a successful no-op.
    expect(verdict?.delivered).toBe(false);
  });

  // Guard-account resolution (wsServer.resolveGuardAccountId reads this list).
  it("exposes the connected terminal list so an omitted accountId resolves the same way delivery does", async () => {
    // The risk guards read per-account cached telemetry. If they can't see
    // which lone terminal an unaddressed command is bound for, they all fail
    // open while relay.ts still delivers the order -- guards skipped, trade
    // placed. This list is what closes that gap.
    expect(ws.connectedAccounts()).toEqual([]);

    const t = terminal({ accountId: "acct-solo" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-solo"));

    expect(ws.connectedAccounts()).toEqual(["acct-solo"]);

    // A second terminal makes it ambiguous again -- delivery refuses to
    // guess here, so the guards must refuse too rather than pick one.
    const t2 = terminal({ accountId: "acct-solo-2" });
    await t2.connect();
    await waitFor(() => bridge.isConnected("acct-solo-2"));

    expect(ws.connectedAccounts()).toHaveLength(2);
  });

  // Dynamic Symbol Synchronization (relay.ts + utils/symbolMapper.ts).
  it("does not put a symbol request ahead of the first real command on a fresh connect", async () => {
    // The EA exports its Market Watch unprompted after INIT, so the bridge
    // must stay silent on connect -- anything it volunteered here would be
    // the first line every terminal reads, ahead of a queued order.
    const t = terminal({ accountId: "acct-quiet" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-quiet"));

    await sleep(150);
    expect(t.received).toHaveLength(0);
  });

  it("pulls a fresh Market Watch export from one terminal when its cache is empty", async () => {
    const t = terminal({ accountId: "acct-sym" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-sym"));

    ws.emitSymbolRefreshRequest("acct-sym");

    await t.waitForMessages(1);
    expect(t.received[0].type).toBe("GET_MARKET_WATCH_SYMBOLS");
  });

  it("asks every terminal when no single account could be resolved", async () => {
    const t1 = terminal({ accountId: "acct-e" });
    const t2 = terminal({ accountId: "acct-f" });
    await Promise.all([t1.connect(), t2.connect()]);
    await waitFor(() => bridge.isConnected("acct-e") && bridge.isConnected("acct-f"));

    ws.emitSymbolRefreshRequest(undefined);

    await Promise.all([t1.waitForMessages(1), t2.waitForMessages(1)]);
    expect(t1.received[0].type).toBe("GET_MARKET_WATCH_SYMBOLS");
    expect(t2.received[0].type).toBe("GET_MARKET_WATCH_SYMBOLS");
  });

  it("delivers a command's symbol in the receiving terminal's own spelling", async () => {
    const t = terminal({ accountId: "acct-map" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-map"));

    // Stand in for the MARKET_WATCH_SYMBOLS export wsServer would have
    // cached; relay.ts resolves against this same shared catalog.
    symbolCatalog.setSymbols("acct-map", ["EURUSDm", "XAUUSDm"]);

    ws.emitFromApp(
      "EXECUTE_ORDER",
      { orderId: "order-mapped", symbol: "XAUUSD", side: "BUY", volume: 1, stopLoss: 1900 },
      { clientId: "client-1", accountId: "acct-map", broadcast: false, timestamp: Date.now(), vpsReceivedMs: Date.now() }
    );

    await t.waitForMessages(1);
    expect((t.received[0].payload as { symbol: string }).symbol).toBe("XAUUSDm");
    symbolCatalog.clear("acct-map");
  });

  it("resolves a broadcast symbol per terminal rather than once for all of them", async () => {
    // The whole reason mapping happens at delivery: one app-side "XAUUSD"
    // legitimately needs a different spelling on each connected broker.
    const t1 = terminal({ accountId: "acct-g" });
    const t2 = terminal({ accountId: "acct-h" });
    await Promise.all([t1.connect(), t2.connect()]);
    await waitFor(() => bridge.isConnected("acct-g") && bridge.isConnected("acct-h"));

    symbolCatalog.setSymbols("acct-g", ["XAUUSDm"]);
    symbolCatalog.setSymbols("acct-h", ["GOLD"]);

    ws.emitFromApp(
      "DEPLOY_STRATEGY_Z_VWAP",
      { deployId: "d-copier", symbol: "XAUUSD", totalRiskPercent: 1 },
      { clientId: "client-1", timestamp: Date.now(), broadcast: true, vpsReceivedMs: Date.now() }
    );

    await Promise.all([t1.waitForMessages(1), t2.waitForMessages(1)]);
    expect((t1.received[0].payload as { symbol: string }).symbol).toBe("XAUUSDm");
    expect((t2.received[0].payload as { symbol: string }).symbol).toBe("GOLD");
    symbolCatalog.clear("acct-g");
    symbolCatalog.clear("acct-h");
  });

  it("forgets a terminal's cached Market Watch when it disconnects", async () => {
    const t = terminal({ accountId: "acct-stale" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-stale"));
    symbolCatalog.setSymbols("acct-stale", ["EURUSDm"]);

    t.close();
    await waitFor(() => !bridge.isConnected("acct-stale"));
    // A gone terminal must not keep answering the picker with a list that
    // may not even describe the account now attached.
    expect(symbolCatalog.hasCatalog("acct-stale")).toBe(false);
  });

  it("forgets a terminal's cached EA_CONFIG when it disconnects", async () => {
    // Rescue tuning overrides live in the EA's RAM and do not survive a
    // restart -- it reverts to MT5's Inputs dialog. Replaying a pre-restart
    // frame would show the app overrides that are no longer in force, which
    // is worse than showing nothing.
    const t = terminal({ accountId: "acct-tuned" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-tuned"));

    t.close();
    await waitFor(() => !bridge.isConnected("acct-tuned"));
    expect(ws.clearedEaConfigFor).toContain("acct-tuned");
  });

  it("forgets a terminal's replayed account state when it disconnects", async () => {
    // An app opened after this terminal went away must not list it as a live
    // account -- nor offer it as a copy-trade target.
    const t = terminal({ accountId: "acct-gone" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-gone"));

    t.close();
    await waitFor(() => !bridge.isConnected("acct-gone"));
    expect(ws.clearedReplayCachesFor).toContain("acct-gone");
  });

  it("keeps an EA that reports account 0 (terminal not logged in yet) unregistered until it re-registers with its login", async () => {
    const reasons: string[] = [];
    bridge.onHandshakeDropped((reason) => reasons.push(reason));

    // Two terminals the bridge just launched, both EAs up before their logins land.
    const first = terminal({ accountId: 0 });
    const second = terminal({ accountId: "0:XGrid" });
    await first.connect();
    await second.connect();
    first.sendAccountInfo();
    second.sendAccountInfo();
    await sleep(100);

    // No phantom account "0" for the app, and neither evicted the other.
    expect(bridge.listAccountIds()).toEqual([]);
    expect(ws.broadcasts).toHaveLength(0);
    expect(reasons).toEqual(["awaiting_login", "awaiting_login"]);

    // The login lands: the EA drops that socket and comes back as its account.
    first.close();
    await sleep(50);
    const real = terminal({ accountId: 25049779 });
    await real.connect();
    await waitFor(() => bridge.isConnected("25049779"));
    real.sendAccountInfo();
    await waitFor(() => ws.broadcasts.length === 1);

    expect(bridge.listAccountIds()).toEqual(["25049779"]);
    expect(ws.broadcasts[0]).toMatchObject({ type: "ACCOUNT_INFO", accountId: "25049779" });
    // The account-0 socket closing was expected: no "terminal disconnected", no dropped handshake.
    expect(ws.clearedReplayCachesFor).toEqual([]);
    expect(reasons).toEqual(["awaiting_login", "awaiting_login"]);
  });

  it("removes a terminal from active_terminals when its socket disconnects", async () => {
    const t = terminal({ accountId: 555 });
    await t.connect();
    await waitFor(() => bridge.isConnected("555"));

    t.close();
    await waitFor(() => !bridge.isConnected("555"));
    expect(bridge.listAccountIds()).toEqual([]);
  });

  // Multi-Timeframe Structure & POI Engine. The engine's two read requests
  // are routed deliberately differently, and getting either backwards is a
  // silent behavioural change -- a cached read that suddenly costs MT5 time
  // on every screen open, or a re-run that can never reach the EA and so
  // never answers. These two tests pin the split.
  it("does not forward GET_STRUCTURE_SNAPSHOT to the EA (the bridge answers it from cache)", async () => {
    const t = terminal({ accountId: "acct-structure-read" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-structure-read"));

    ws.emitFromApp("GET_STRUCTURE_SNAPSHOT", { symbol: "XAUUSD" }, {
      clientId: "client-1",
      timestamp: Date.now(),
      broadcast: false,
      vpsReceivedMs: Date.now(),
    });

    await sleep(150);
    expect(t.received).toHaveLength(0);
  });

  it("forwards REQUEST_STRUCTURE_ANALYSIS to the EA, since no cache can answer a different preset", async () => {
    const t = terminal({ accountId: "acct-structure-rerun" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-structure-rerun"));

    ws.emitFromApp("REQUEST_STRUCTURE_ANALYSIS", { symbol: "XAUUSD", preset: "SCALP", requestId: "sr-1" }, {
      clientId: "client-1",
      timestamp: Date.now(),
      broadcast: false,
      vpsReceivedMs: Date.now(),
    });

    await t.waitForMessages(1);
    expect(t.received[0]).toMatchObject({
      type: "REQUEST_STRUCTURE_ANALYSIS",
      payload: { symbol: "XAUUSD", preset: "SCALP", requestId: "sr-1" },
    });
  });

  // News feed (docs/NEWS_FEED_PLAN.md): the EA has no concept of news at
  // all, so unlike REQUEST_STRUCTURE_ANALYSIS above, GET_NEWS has no
  // forwarded sibling -- it is answered entirely from the bridge's own
  // global cache and must never reach MT5.
  it("does not forward GET_NEWS to the EA (the bridge answers it from its own cache)", async () => {
    const t = terminal({ accountId: "acct-news" });
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-news"));

    ws.emitFromApp("GET_NEWS", {}, {
      clientId: "client-1",
      timestamp: Date.now(),
      broadcast: false,
      vpsReceivedMs: Date.now(),
    });

    await sleep(150);
    expect(t.received).toHaveLength(0);
  });

  // Regression test for the "XAUUSD stops updating / account goes offline
  // right after being added" bug: a freshly cloned terminal's first-ever
  // boot runs MetaEditor's one-time full recompile (observed ~47s), which
  // blocks the EA's entire event loop -- no PONG replies at all during that
  // window. At HEARTBEAT_INTERVAL_MS=3000 (this suite's config) and
  // MISSED_HEARTBEAT_LIMIT=2, that alone used to be enough for the TCP
  // heartbeat watchdog to destroy the socket before the terminal even
  // finished starting. STARTUP_HEARTBEAT_GRACE_MS must keep a freshly
  // registered terminal connected through several missed PONGs.
  it("does not disconnect a freshly registered terminal that misses several heartbeats (startup compile stall)", async () => {
    const t = terminal({ accountId: "acct-fresh-boot" });
    // Deliberately never answers PING with PONG, simulating an EA whose
    // event loop is blocked in a one-time compile.
    await t.connect();
    await waitFor(() => bridge.isConnected("acct-fresh-boot"));

    // Outlast MISSED_HEARTBEAT_LIMIT (2) heartbeat intervals (3000ms each in
    // this suite's env) several times over -- long enough that the OLD
    // behavior (no startup grace) would already have destroyed the socket.
    await sleep(8000);

    expect(bridge.isConnected("acct-fresh-boot")).toBe(true);
    expect(bridge.listAccountIds()).toContain("acct-fresh-boot");
  }, 15000);
});

describe("hasLoggedInAccount", () => {
  it.each([
    ["25049779", true],
    ["25049779:XGrid", true],
    ["0", false],
    ["0:XGrid", false],
    ["000", false],
    ["", false],
    [":XGrid", false],
  ])("%j -> %s", (accountId, expected) => {
    expect(hasLoggedInAccount(accountId)).toBe(expected);
  });
});
