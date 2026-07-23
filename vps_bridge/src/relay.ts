import type { WsRelayServer } from "./ws/wsServer";
import type { TcpBridgeServer } from "./tcp/tcpBridge";
import { createLogger } from "./logger";
import type { MessageType } from "./schemas/types";

const logger = createLogger("relay");

interface EaEnvelope {
  type: MessageType;
  payload: unknown;
}

/** Glues the Android-facing WSS server to the EA-facing TCP bridge. */
export function wireRelay(wsServer: WsRelayServer, tcpBridge: TcpBridgeServer): void {
  const forwardedToEa: MessageType[] = [
    "EXECUTE_ORDER",
    "CLOSE_POSITION",
    "SET_GLOBAL_BREAKEVEN",
    "DEPLOY_STRATEGY_X",
    "CANCEL_PENDINGS",
    "CLOSE_ALL",
    "NUKE_ALL",
    "SET_BASKET_TARGET",
    "SET_BASKET_EQUITY_TRAIL",
    "SCALE_OUT",
    "SET_TIME_EXIT_RULE",
  ];

  wsServer.onMessage((type, payload, meta) => {
    if (forwardedToEa.includes(type)) {
      const delivered = tcpBridge.send({ type, payload, timestamp: meta.timestamp });
      if (!delivered) {
        logger.error(`Failed to deliver ${type}: EA not connected`, { clientId: meta.clientId });
      }
    } else {
      logger.debug("Received message not forwarded to EA", { type, clientId: meta.clientId });
    }
  });

  tcpBridge.onMessage((message) => {
    if (isEaEnvelope(message)) {
      wsServer.broadcast(message.type, message.payload);
    } else {
      logger.warn("Discarding malformed EA message", { message });
    }
  });
}

function isEaEnvelope(message: unknown): message is EaEnvelope {
  return typeof message === "object" && message !== null && "type" in message && "payload" in message;
}
