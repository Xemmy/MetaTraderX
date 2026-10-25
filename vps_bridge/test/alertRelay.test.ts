import fs from "fs";
import os from "os";
import path from "path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { wireRelay } from "../src/relay";
import { AlertRuleStore } from "../src/alerts/alertRuleStore";
import { criticalEventNotifier } from "../src/notifications/criticalEventNotifier";
import type { WsRelayServer } from "../src/ws/wsServer";
import type { TcpBridgeServer } from "../src/tcp/tcpBridge";

/** Just enough of both servers for wireRelay to register its handlers, with the EA-frame handler captured. */
function harness(alertRules?: AlertRuleStore) {
  let onEaMessage: (accountId: string, message: unknown) => void = () => {};
  let onAppMessage: (type: string, payload: unknown, meta: Record<string, unknown>) => unknown = () => undefined;
  let onTerminalConnected: (accountId: string, broker: string) => void = () => {};
  const wsServer = {
    onConnectedAccounts: vi.fn(),
    onMessage: (handler: typeof onAppMessage) => {
      onAppMessage = handler;
    },
    onSymbolRefreshRequest: vi.fn(),
    broadcast: vi.fn(),
    broadcastAlertFired: vi.fn(),
  };
  const tcpBridge = {
    onMessage: (handler: typeof onEaMessage) => {
      onEaMessage = handler;
    },
    onTerminalConnected: (handler: typeof onTerminalConnected) => {
      onTerminalConnected = handler;
    },
    onHandshakeDropped: vi.fn(),
    onTerminalDisconnected: vi.fn(),
    listAccountIds: () => ["acc-1"],
    sendToAccount: vi.fn().mockReturnValue(true),
  };
  wireRelay(wsServer as unknown as WsRelayServer, tcpBridge as unknown as TcpBridgeServer, undefined, alertRules);
  return {
    wsServer,
    tcpBridge,
    send: (accountId: string, message: unknown) => onEaMessage(accountId, message),
    fromApp: (type: string, payload: unknown) => onAppMessage(type, payload, { clientId: "c", timestamp: 1, vpsReceivedMs: 2 }),
    terminalConnects: (accountId: string) => onTerminalConnected(accountId, "broker"),
  };
}

describe("relay -> bridge-side alerts", () => {
  const dirs: string[] = [];
  const store = () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "alert-relay-"));
    dirs.push(dir);
    const s = new AlertRuleStore(path.join(dir, "rules.json"));
    s.replaceAll([
      { id: "r1", symbol: "XAUUSD", kind: "priceCross", direction: "up", threshold: 2400, enabled: true, oneShot: true, cooldownSeconds: 0 },
    ]);
    return s;
  };

  afterEach(() => {
    vi.restoreAllMocks();
    for (const dir of dirs.splice(0)) fs.rmSync(dir, { recursive: true, force: true });
  });

  it("relays the frame, then pushes ALERT_FIRED and pages once when a rule fires", () => {
    const notify = vi.spyOn(criticalEventNotifier, "notify").mockResolvedValue();
    const { wsServer, send } = harness(store());
    const frame = { type: "TICK", payload: { symbol: "XAUUSD", bid: 2401, ask: 2401.4, spreadPoints: 40, timestamp: 1 } };

    send("acc-1", frame);
    send("acc-1", frame);

    expect(wsServer.broadcast).toHaveBeenCalledTimes(2);
    expect(wsServer.broadcastAlertFired).toHaveBeenCalledTimes(1);
    expect(notify).toHaveBeenCalledTimes(1);
    expect(notify.mock.calls[0][0]).toMatchObject({
      kind: "ALERT_RULE",
      accountId: "acc-1",
      dedupeKey: "alert:r1",
      message: "MetaTraderX alert: XAUUSD crossed above 2400.",
    });
  });

  it("still relays when alert evaluation throws", () => {
    const s = store();
    vi.spyOn(s, "onEaFrame").mockImplementation(() => {
      throw new Error("boom");
    });
    const { wsServer, send } = harness(s);
    send("acc-1", { type: "TICK", payload: {} });
    expect(wsServer.broadcast).toHaveBeenCalledTimes(1);
  });

  it("is inert without a store", () => {
    const { wsServer, send } = harness();
    send("acc-1", { type: "TICK", payload: { symbol: "XAUUSD", bid: 9999, ask: 9999 } });
    expect(wsServer.broadcastAlertFired).not.toHaveBeenCalled();
  });
});

describe("relay -> watch list replay", () => {
  it("replays the last SUBSCRIBE_SYMBOLS to a terminal that reconnects", () => {
    const { tcpBridge, fromApp, terminalConnects } = harness();
    fromApp("SUBSCRIBE_SYMBOLS", { symbols: ["XAUUSD", "EURUSD"] });
    expect(tcpBridge.sendToAccount).toHaveBeenCalledTimes(1);

    terminalConnects("acc-1");
    expect(tcpBridge.sendToAccount).toHaveBeenCalledTimes(2);
    expect(tcpBridge.sendToAccount.mock.calls[1]).toEqual(tcpBridge.sendToAccount.mock.calls[0]);
  });

  it("sends nothing to a terminal no watch list was ever delivered to", () => {
    const { tcpBridge, terminalConnects } = harness();
    terminalConnects("acc-1");
    expect(tcpBridge.sendToAccount).not.toHaveBeenCalled();
  });
});
