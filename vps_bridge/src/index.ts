import * as Sentry from "@sentry/node";
import { config } from "./config";
import { createLogger } from "./logger";
import { WsRelayServer } from "./ws/wsServer";
import { TcpBridgeServer } from "./tcp/tcpBridge";
import { wireRelay } from "./relay";

const logger = createLogger("bootstrap");

if (config.sentry.dsn) {
  Sentry.init({ dsn: config.sentry.dsn, environment: config.env });
}

function main(): void {
  const wsServer = new WsRelayServer();
  const tcpBridge = new TcpBridgeServer();

  wireRelay(wsServer, tcpBridge);

  wsServer.start();
  tcpBridge.start();

  const shutdown = (signal: string): void => {
    logger.info("Shutting down", { signal });
    wsServer.stop();
    tcpBridge.stop();
    process.exit(0);
  };

  process.on("SIGINT", () => shutdown("SIGINT"));
  process.on("SIGTERM", () => shutdown("SIGTERM"));
  process.on("uncaughtException", (err) => {
    logger.error("Uncaught exception", { error: err.message, stack: err.stack });
    Sentry.captureException(err);
  });
  process.on("unhandledRejection", (reason) => {
    logger.error("Unhandled rejection", { reason: String(reason) });
    Sentry.captureException(reason);
  });

  logger.info("vps_bridge started", { wssPort: config.wss.port, tcpPort: config.tcp.port });
}

main();
