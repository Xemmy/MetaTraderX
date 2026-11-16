import * as Sentry from "@sentry/node";
import { config, BRIDGE_VERSION } from "./config";
import { checkCertificate } from "./doctor";
import { createLogger } from "./logger";
import { WsRelayServer } from "./ws/wsServer";
import { TcpBridgeServer } from "./tcp/tcpBridge";
import { wireRelay } from "./relay";
import { createTerminalProvisioner } from "./terminals/terminalProvisioner";
import { AlertRuleStore } from "./alerts/alertRuleStore";
import { EquityJournal } from "./persistence/equityJournal";
import { TradingPlanStore } from "./plan/tradingPlanStore";

const logger = createLogger("bootstrap");

if (config.sentry.dsn) {
  Sentry.init({ dsn: config.sentry.dsn, environment: config.env });
}

function main(): void {
  const wsServer = new WsRelayServer();
  const tcpBridge = new TcpBridgeServer();

  const terminalProvisioner = createTerminalProvisioner(() => tcpBridge.listAccountIds());
  terminalProvisioner.load();
  wsServer.attachTerminalProvisioner(terminalProvisioner);

  const alertRules = new AlertRuleStore(config.alertRules.path);
  alertRules.load();
  wsServer.attachAlertRuleStore(alertRules);
  logger.info("Alert rules loaded", { rules: alertRules.size });

  const equityJournal = new EquityJournal();
  wsServer.attachEquityJournal(equityJournal);

  const tradingPlans = new TradingPlanStore(config.tradingPlan.path);
  tradingPlans.load();
  wsServer.attachTradingPlanStore(tradingPlans);
  logger.info("Trading plans loaded", { accounts: tradingPlans.size });

  wireRelay(wsServer, tcpBridge, terminalProvisioner, alertRules);

  wsServer.start();
  tcpBridge.start();
  // Relaunch any app-added terminal that isn't running (e.g. after a VPS
  // reboot). A no-op unless TERMINAL_TEMPLATE_DIR is configured.
  void terminalProvisioner.resumeAll();

  /** Bounds how long a shutdown waits on Sentry, so a slow/unreachable DSN can't wedge the exit. */
  const SENTRY_FLUSH_TIMEOUT_MS = 2000;
  /** Same bound for writing out the equity samples still in memory and any queued trading-plan save -- a stuck disk must not wedge the exit either. */
  const EQUITY_FLUSH_TIMEOUT_MS = 2000;

  let shuttingDown = false;
  const shutdown = async (signal: string, exitCode = 0): Promise<void> => {
    // A second signal (or an exception during teardown) must not re-enter and
    // double-close sockets already being torn down.
    if (shuttingDown) return;
    shuttingDown = true;

    logger.info("Shutting down", { signal });
    terminalProvisioner.stop();
    wsServer.stop();
    tcpBridge.stop();
    // The interval each account still has open in memory would otherwise be
    // lost on every restart. After the sockets close, so no further reading
    // arrives behind the flush.
    await Promise.race([
      Promise.all([equityJournal.flush(), tradingPlans.flush()]).catch(() => undefined),
      new Promise<void>((resolve) => setTimeout(resolve, EQUITY_FLUSH_TIMEOUT_MS).unref()),
    ]);
    // Otherwise the exit below discards whatever crash report prompted it --
    // the reports that matter most are exactly the ones on this path.
    if (config.sentry.dsn) {
      await Sentry.flush(SENTRY_FLUSH_TIMEOUT_MS).catch(() => undefined);
    }
    process.exit(exitCode);
  };

  process.on("SIGINT", () => void shutdown("SIGINT"));
  process.on("SIGTERM", () => void shutdown("SIGTERM"));

  process.on("uncaughtException", (err) => {
    logger.error("Uncaught exception", { error: err.message, stack: err.stack });
    Sentry.captureException(err);
    // Deliberately fatal. Node's default is to terminate here; catching the
    // exception and carrying on leaves the process in an undefined state --
    // and this process relays real orders to a live trading account, so
    // "keep running and hope" is the wrong trade. Close the sockets, flush
    // the report, exit non-zero, and let the supervisor restart clean.
    void shutdown("uncaughtException", 1);
  });

  process.on("unhandledRejection", (reason) => {
    logger.error("Unhandled rejection", { reason: String(reason) });
    Sentry.captureException(reason);
    void shutdown("unhandledRejection", 1);
  });

  // TLS certificate expiry: warn at startup (and so on every restart) when it
  // is within 14 days of expiring, or already expired.
  const cert = checkCertificate(config.wss.tlsCertPath);
  if (cert.status === "fail") logger.error("TLS certificate problem", { detail: cert.detail, fix: cert.fix });
  else if (cert.status === "warn") logger.warn("TLS certificate expires soon", { detail: cert.detail, fix: cert.fix });

  logger.info("vps_bridge started", {
    version: BRIDGE_VERSION,
    wssPort: config.wss.port,
    tcpPort: config.tcp.port,
  });
}

main();
