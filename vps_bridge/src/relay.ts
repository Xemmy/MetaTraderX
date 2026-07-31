import type { WsRelayServer } from "./ws/wsServer";
import type { TcpBridgeServer } from "./tcp/tcpBridge";
import { createLogger } from "./logger";
import type { MessageType } from "./schemas/types";

const logger = createLogger("relay");

interface EaEnvelope {
  type: MessageType;
  payload: unknown;
}

/**
 * Glues the Android-facing WSS server to the EA-facing TCP bridge, with
 * multi-account routing (CLAUDE.md "simultaneous multi-account routing")
 * and Trade Copier broadcast mode layered on top:
 *   - `broadcast: true` on the incoming envelope fans the command out to
 *     every connected MT5 terminal at once.
 *   - Otherwise `accountId` picks a single terminal to route to.
 *   - If neither is present and exactly one terminal is connected, it's
 *     routed there (single-account setups don't need to specify it).
 */
export function wireRelay(wsServer: WsRelayServer, tcpBridge: TcpBridgeServer): void {
  // GET_REGIME_SNAPSHOT is absent by design: wsServer.ts answers it from
  // its own cache and returns before ever reaching this handler, so the EA
  // never sees a pre-trade analysis request.
  const forwardedToEa: MessageType[] = [
    "EXECUTE_ORDER",
    "CLOSE_POSITION",
    "SET_GLOBAL_BREAKEVEN",
    "DEPLOY_STRATEGY_X",
    "DEPLOY_STRATEGY_Z_VWAP",
    "CANCEL_PENDINGS",
    "CLOSE_ALL",
    "NUKE_ALL",
    "REVERSE_ALL",
    "PANIC_BREAKEVEN",
    "SET_BASKET_TARGET",
    "SET_BASKET_EQUITY_TRAIL",
    "SCALE_OUT",
    "SET_TIME_EXIT_RULE",
    "MODIFY_SL_TP",
    "SET_RUNNER_ISOLATION",
    "RESET_ZONE",
    "ENABLE_AUTO_STRATEGY",
    "DISABLE_AUTO_STRATEGY",
  ];

  wsServer.onMessage((type, payload, meta) => {
    if (!forwardedToEa.includes(type)) {
      logger.debug("Received message not forwarded to EA", { type, clientId: meta.clientId });
      return;
    }

    // tVpsReceivedMs is Phase 7's t_vps_received hop -- the EA reads it (and
    // the envelope's own `timestamp`, t_mobile_sent) only off EXECUTE_ORDER,
    // but it's harmless to include on every forwarded type.
    const message = { type, payload, timestamp: meta.timestamp, tVpsReceivedMs: meta.vpsReceivedMs };

    if (meta.broadcast) {
      const count = tcpBridge.broadcastToAll(message);
      logger.info(`Broadcast ${type} to ${count} terminal(s) (Trade Copier)`, { clientId: meta.clientId });
      return;
    }

    const accountId = meta.accountId ?? resolveImplicitAccountId(tcpBridge);
    if (!accountId) {
      logger.error(`Failed to deliver ${type}: no accountId given and multiple/no terminals connected`, {
        clientId: meta.clientId,
        connectedTerminals: tcpBridge.listAccountIds(),
      });
      return;
    }

    const delivered = tcpBridge.sendToAccount(accountId, message);
    if (!delivered) {
      logger.error(`Failed to deliver ${type}: terminal ${accountId} not connected`, { clientId: meta.clientId });
    }
  });

  tcpBridge.onMessage((accountId, message) => {
    if (isEaEnvelope(message)) {
      wsServer.broadcast(message.type, message.payload, accountId);
    } else {
      logger.warn("Discarding malformed EA message", { accountId, message });
    }
  });

  tcpBridge.onTerminalConnected((accountId, broker) => {
    logger.info("Terminal registered", { accountId, broker, activeTerminals: tcpBridge.listAccountIds().length });
  });

  tcpBridge.onTerminalDisconnected((accountId) => {
    logger.info("Terminal unregistered", { accountId, activeTerminals: tcpBridge.listAccountIds().length });
  });
}

/** Single-terminal convenience: no need for the app to send accountId when there's only one MT5 connected. */
function resolveImplicitAccountId(tcpBridge: TcpBridgeServer): string | undefined {
  const ids = tcpBridge.listAccountIds();
  return ids.length === 1 ? ids[0] : undefined;
}

function isEaEnvelope(message: unknown): message is EaEnvelope {
  return typeof message === "object" && message !== null && "type" in message && "payload" in message;
}
