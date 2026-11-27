import type { WsRelayServer } from "./ws/wsServer";
import type { TcpBridgeServer } from "./tcp/tcpBridge";
import type { TerminalProvisioner } from "./terminals/terminalProvisioner";
import { createLogger } from "./logger";
import type { MessageType } from "./schemas/types";
import { symbolCatalog, withResolvedSymbol } from "./utils/symbolMapper";
import { criticalEventNotifier, buildAlertRuleMessage, buildTerminalDisconnectedMessage } from "./notifications/criticalEventNotifier";
import type { AlertRuleStore } from "./alerts/alertRuleStore";

const logger = createLogger("relay");

interface EaEnvelope {
  type: MessageType;
  payload: unknown;
}

/**
 * Every app-originated message type the relay hands to the EA.
 *
 * Exported so a test can assert membership: adding a MessageType without
 * adding it here compiles perfectly and then silently drops the command at
 * runtime, which is a failure mode `tsc` cannot see.
 *
 * Read requests split two ways, and the split is deliberate:
 *
 *   - GET_REGIME_SNAPSHOT, GET_STRUCTURE_SNAPSHOT, GET_AVAILABLE_SYMBOLS,
 *     Q_ASSISTANT and GET_NEWS are absent by design: wsServer.ts answers all
 *     five itself (the first three from its own per-account caches,
 *     Q_ASSISTANT from the context the app already sent inline, GET_NEWS
 *     from the one process-wide news cache) and returns before ever
 *     reaching this handler, so the EA never sees a pre-trade analysis
 *     request, a symbol-picker refresh, an assistant question, or a news
 *     request -- it has nothing to do with any of them. News in particular
 *     never reaches MT5 at all, by design (docs/NEWS_FEED_PLAN.md): it is
 *     purely informational and carries no order-path implication.
 *   - GET_TRADE_HISTORY and GET_EQUITY_HISTORY are absent for the same
 *     reason: wsServer.ts answers both from the bridge's own files
 *     (persistence/tradeJournal.ts, persistence/equityJournal.ts). The EA
 *     keeps no journal and has nothing to add to either.
 *   - SET_TRADING_PLAN is absent: wsServer.ts stores the plan in
 *     plan/tradingPlanStore.ts and enforces it in its own pre-trade guards.
 *     The EA never sees a plan; it only stops receiving the entries the
 *     plan refuses.
 *   - SYNC_ALERT_RULES is absent too: wsServer.ts stores the rules in
 *     alerts/alertRuleStore.ts, and this file evaluates them against the
 *     EA frames below. The EA never sees alert rules.
 *   - ADD_ACCOUNT, RESTART_TERMINAL, STOP_TERMINAL, START_TERMINAL, DELETE_TERMINAL and LIST_MANAGED_TERMINALS are absent
 *     too, but they are not reads: wsServer.ts hands them to
 *     terminals/terminalProvisioner.ts, which starts and stops MT5
 *     terminals on the VPS. No EA can act on them -- an account being added
 *     has no EA yet, and a terminal being restarted is the EA's own host.
 *   - REQUEST_STRUCTURE_ANALYSIS *is* forwarded, and is the only analysis
 *     type that is. It cannot be answered from cache: the bridge holds one
 *     structural reading per account (the EA's default preset), and a re-run
 *     on another preset reads timeframes that were never fetched. It stays
 *     read-only regardless -- the EA answers it with an MTF_STRUCTURE
 *     broadcast and nothing else, and rate-limits it so a client cannot
 *     spend unbounded MT5 tick budget.
 */
export const forwardedToEa: MessageType[] = [
  "EXECUTE_ORDER",
  "CLOSE_POSITION",
  "SET_GLOBAL_BREAKEVEN",
  "SET_GLOBAL_BREAKEVEN_TRAIL",
  "DEPLOY_STRATEGY_X",
  "DEPLOY_STRATEGY_Z_VWAP",
  "DEPLOY_STRATEGY_N_NIGHT_SCALP",
  "DEPLOY_STRATEGY_S_SWING",
  "DEPLOY_MAX_LOT_LADDER",
  "STOP_STRATEGY_DEPLOY",
  "DEPLOY_TRADE_ZONE",
  "PAUSE_TRADE_ZONE",
  "RESUME_TRADE_ZONE",
  "REMOVE_TRADE_ZONE",
  "CANCEL_PENDINGS",
  "CANCEL_PENDING_ORDER",
  "MODIFY_PENDING_ORDER",
  "CLOSE_ALL",
  "NUKE_ALL",
  "REVERSE_ALL",
  "PANIC_BREAKEVEN",
  "SET_BASKET_TARGET",
  "SET_BASKET_EQUITY_TRAIL",
  "SET_SYMBOL_BREAKEVEN_CLOSE",
  "SET_SYMBOL_BREAKEVEN_LOCK",
  "SCALE_OUT",
  "REDUCE_POSITION",
  "CLOSE_POSITIONS",
  "RESCUE_HEDGE",
  "SET_EA_CONFIG",
  "START_PROFIT_CYCLE",
  "STOP_PROFIT_CYCLE",
  "SET_TIME_EXIT_RULE",
  "MODIFY_SL_TP",
  "SET_TP_LADDER",
  "MODIFY_GRID",
  "SET_RUNNER_ISOLATION",
  "SET_GRID_RUN_MODE",
  "RESET_ZONE",
  "RESET_SAFETY_LOCKOUT",
  "ACTIVATE_DORMANT_GRID",
  "ENABLE_AUTO_STRATEGY",
  "DISABLE_AUTO_STRATEGY",
  "SUBSCRIBE_SYMBOLS",
  "REQUEST_STRUCTURE_ANALYSIS",
];

/**
 * Glues the Android-facing WSS server to the EA-facing TCP bridge, with
 * multi-account routing (CLAUDE.md "simultaneous multi-account routing")
 * and Trade Copier broadcast mode layered on top:
 *   - `broadcast: true` on the incoming envelope fans the command out to
 *     every connected MT5 terminal at once -- or, when wsServer ran the
 *     pre-trade guards per terminal, to just the ones that passed.
 *   - Otherwise `accountId` picks a single terminal to route to.
 *   - If neither is present and exactly one terminal is connected, it's
 *     routed there (single-account setups don't need to specify it).
 */

export function wireRelay(
  wsServer: WsRelayServer,
  tcpBridge: TcpBridgeServer,
  terminalProvisioner?: TerminalProvisioner,
  alertRules?: AlertRuleStore
): void {
  // Lets the WSS side resolve an omitted accountId to the same terminal this
  // file would route to, so the pre-trade guards read the telemetry of the
  // account that is actually about to receive the order. See
  // WsRelayServer.resolveGuardAccountId.
  wsServer.onConnectedAccounts(() => tcpBridge.listAccountIds());

  /**
   * The last SUBSCRIBE_SYMBOLS frame delivered to each terminal, replayed
   * when that terminal reconnects. The EA's watch list lives only in memory,
   * so an MT5 restart while the app is closed would otherwise leave every
   * symbol but the chart's unstreamed -- and bridge-side alert rules on
   * those symbols silent -- until the app happens to reopen.
   */
  const lastWatchListByAccount = new Map<string, unknown>();

  wsServer.onMessage((type, payload, meta) => {
    if (!forwardedToEa.includes(type)) {
      logger.debug("Received message not forwarded to EA", { type, clientId: meta.clientId });
      // Not a delivery failure: these types are answered by the bridge
      // itself, so there is nothing to report as undeliverable.
      return { delivered: true };
    }

    // tVpsReceivedMs is Phase 7's t_vps_received hop -- the EA reads it (and
    // the envelope's own `timestamp`, t_mobile_sent) only off EXECUTE_ORDER,
    // but it's harmless to include on every forwarded type.
    //
    // `payload` is symbol-resolved per destination rather than once up
    // front (Dynamic Symbol Synchronization): during a Trade Copier
    // broadcast the same "XAUUSD" can legitimately need to go out as
    // "XAUUSDm" to one terminal and "GOLD" to the next. A no-op for
    // symbol-less commands and for any terminal with no Market Watch
    // export or no confident match -- see utils/symbolMapper.ts.
    const buildMessage = (targetAccountId: string | undefined) => ({
      type,
      // A guard-checked broadcast carries each terminal's own payload copy
      // (e.g. DEPLOY_STRATEGY_X's per-account `is_dormant`).
      payload: withResolvedSymbol(
        type,
        (targetAccountId !== undefined ? meta.payloadByAccount?.get(targetAccountId) : undefined) ?? payload,
        targetAccountId
      ),
      timestamp: meta.timestamp,
      tVpsReceivedMs: meta.vpsReceivedMs,
    });

    if (meta.broadcast) {
      let count = 0;
      // Only the terminals whose pre-trade guards passed (wsServer.ts), when
      // the bridge ran them; otherwise every connected terminal.
      for (const targetAccountId of meta.deliveryTargets ?? tcpBridge.listAccountIds()) {
        const message = buildMessage(targetAccountId);
        if (tcpBridge.sendToAccount(targetAccountId, message)) {
          count++;
          if (type === "SUBSCRIBE_SYMBOLS") lastWatchListByAccount.set(targetAccountId, message);
        }
      }
      logger.info(`Broadcast ${type} to ${count} terminal(s) (Trade Copier)`, { clientId: meta.clientId });
      // A Trade Copier fan-out that reached nobody is still a failed command:
      // the trader asked for this order on every terminal and got it on none.
      return count > 0
        ? { delivered: true }
        : { delivered: false, reason: "No MT5 terminal is connected to broadcast to" };
    }

    const accountId = meta.accountId ?? resolveImplicitAccountId(tcpBridge);
    if (!accountId) {
      const connectedTerminals = tcpBridge.listAccountIds();
      logger.error(`Failed to deliver ${type}: no accountId given and multiple/no terminals connected`, {
        clientId: meta.clientId,
        connectedTerminals,
      });
      return {
        delivered: false,
        reason:
          connectedTerminals.length === 0
            ? "No MT5 terminal is connected"
            : "Several terminals are connected and the command did not name an accountId",
      };
    }

    const message = buildMessage(accountId);
    const delivered = tcpBridge.sendToAccount(accountId, message);
    if (!delivered) {
      logger.error(`Failed to deliver ${type}: terminal ${accountId} not connected`, { clientId: meta.clientId });
      return { delivered: false, reason: `MT5 terminal ${accountId} is not connected` };
    }
    if (type === "SUBSCRIBE_SYMBOLS") lastWatchListByAccount.set(accountId, message);
    // Attribution trail for every single-account forward, matching the
    // Trade Copier broadcast log a few lines up. Previously only rejections
    // and broadcasts left a trace, so a routine CANCEL_PENDINGS/NUKE_ALL/
    // CLOSE_ALL forwarded to exactly one terminal was indistinguishable in
    // bridge.log from an EA-side auto-cancel -- see the AUDUSDm incident
    // (2026-11-02) that prompted this: 29 grid legs cancelled with no log
    // line anywhere showing which client/device sent the command.
    logger.info(`Forwarded ${type} to terminal ${accountId}`, { clientId: meta.clientId, deviceId: meta.deviceId });
    return { delivered: true };
  });

  tcpBridge.onMessage((accountId, message) => {
    if (isEaEnvelope(message)) {
      wsServer.broadcast(message.type, message.payload, accountId);
      if (alertRules) evaluateAlertRules(wsServer, alertRules, accountId, message);
    } else {
      logger.warn("Discarding malformed EA message", { accountId, message });
    }
  });

  // Dynamic Symbol Synchronization backstop: the EA exports its Market Watch
  // unprompted right after INIT, so the cache is normally warm by the time
  // the app opens its symbol picker. This covers the cases where it isn't --
  // an export dropped by a link flap mid-handshake, or an older EA build that
  // only answers on request. Fired only when wsServer actually finds the
  // cache empty for the account being asked about (never on every connect,
  // which would put a message ahead of the first real command on every fresh
  // socket). Read-only: BridgeEA.mq5 answers with one MARKET_WATCH_SYMBOLS
  // line and nothing else.
  wsServer.onSymbolRefreshRequest((accountId) => {
    const request = { type: "GET_MARKET_WATCH_SYMBOLS", payload: {} };
    if (accountId) {
      tcpBridge.sendToAccount(accountId, request);
      return;
    }
    // No single account resolved (several terminals, none named): ask them
    // all, since each one's answer is cached under its own account_id.
    tcpBridge.broadcastToAll(request);
  });

  tcpBridge.onTerminalConnected((accountId, broker) => {
    logger.info("Terminal registered", { accountId, broker, activeTerminals: tcpBridge.listAccountIds().length });
    // A bridge-launched terminal's INIT is also the proof its login worked.
    terminalProvisioner?.handleEaConnected(accountId);
    const watchList = lastWatchListByAccount.get(accountId);
    if (watchList) tcpBridge.sendToAccount(accountId, watchList);
  });

  tcpBridge.onHandshakeDropped((reason) => terminalProvisioner?.handleHandshakeDropped(reason));

  tcpBridge.onTerminalDisconnected((accountId) => {
    logger.info("Terminal unregistered", { accountId, activeTerminals: tcpBridge.listAccountIds().length });
    terminalProvisioner?.handleEaDisconnected(accountId);
    // Drop the cached Market Watch with the terminal that owned it: a
    // reconnecting EA re-exports on INIT, and a terminal that's gone should
    // not keep answering the app's symbol picker with a stale list (the
    // trader may have swapped which account is attached).
    symbolCatalog.clear(accountId);
    // Same reasoning for the EA's tuning: runtime overrides die with the EA
    // process, so a terminal that comes back has reverted to its compiled
    // inputs and the cached frame would report overrides no longer in force.
    wsServer.clearEaConfig(accountId);
    // And the state frames replayed to newly connecting apps, so an app
    // opened after this terminal went away doesn't list it as a live
    // account (or offer it as a copy-trade target). See
    // clearAccountReplayCaches for what is deliberately kept.
    wsServer.clearAccountReplayCaches(accountId);
    // Critical-event notifier (notifications/criticalEventNotifier.ts):
    // worth paging for even if the app is closed. Fire-and-forget, same
    // reasoning as the EMERGENCY_HALT notification in wsServer.ts.
    // Skipped when the bridge itself took the terminal down: powered off on
    // purpose (STOP_TERMINAL), or mid-restart / stop / delete from the app.
    if (!terminalProvisioner?.isDisconnectExpected(accountId)) {
      void criticalEventNotifier.notify({
        kind: "TERMINAL_DISCONNECTED",
        accountId,
        message: buildTerminalDisconnectedMessage(accountId),
      });
    }
  });
}

/**
 * Bridge-side alerts: runs the stored rules against one EA frame, after it
 * has been relayed. Contained -- an alert bug or a slow notification channel
 * must never hold up or break relaying, so this catches everything and the
 * Telegram/Discord send is fire-and-forget.
 */
function evaluateAlertRules(wsServer: WsRelayServer, alertRules: AlertRuleStore, accountId: string, message: EaEnvelope): void {
  try {
    for (const fired of alertRules.onEaFrame(accountId, message.type, message.payload)) {
      logger.info("Alert rule fired", { ruleId: fired.rule.id, symbol: fired.rule.symbol, accountId });
      wsServer.broadcastAlertFired(fired);
      void criticalEventNotifier.notify({
        kind: "ALERT_RULE",
        accountId,
        message: buildAlertRuleMessage(fired.message),
        dedupeKey: `alert:${fired.rule.id}`,
      });
    }
  } catch (err) {
    logger.error("Alert rule evaluation failed", { accountId, type: message.type, error: String(err) });
  }
}

/** Single-terminal convenience: no need for the app to send accountId when there's only one MT5 connected. */
function resolveImplicitAccountId(tcpBridge: TcpBridgeServer): string | undefined {
  const ids = tcpBridge.listAccountIds();
  return ids.length === 1 ? ids[0] : undefined;
}

function isEaEnvelope(message: unknown): message is EaEnvelope {
  return typeof message === "object" && message !== null && "type" in message && "payload" in message;
}
