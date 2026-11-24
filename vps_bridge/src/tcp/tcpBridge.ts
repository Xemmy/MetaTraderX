import { createServer, type Server, type Socket } from "node:net";
import { config } from "../config";
import { createLogger } from "../logger";
import { isIpAllowed } from "../security/ipAllowlist";
import { asRecord } from "../utils/asRecord";

const logger = createLogger("tcp");

export type TcpMessageHandler = (accountId: string, message: unknown) => void;
export type TerminalConnectedHandler = (accountId: string, broker: string) => void;
export type TerminalDisconnectedHandler = (accountId: string) => void;
/**
 * An EA socket that did not register (terminalProvisioner reads these back on
 * a failed add): it ended without a valid INIT, or -- `awaiting_login` -- it
 * sent one for account 0 because its terminal had not logged in yet.
 */
export type HandshakeDroppedReason = "init_timeout" | "closed_before_init" | "rejected_ip" | "awaiting_login";
export type HandshakeDroppedHandler = (reason: HandshakeDroppedReason) => void;

const RECONNECT_BASE_DELAY_MS = 1000;
const RECONNECT_MAX_DELAY_MS = 15000;

/**
 * Consecutive heartbeat intervals an EA terminal may go without a PONG
 * before its socket is destroyed as unresponsive. 1 (the previous behaviour)
 * meant a single delayed reply -- a busy OnTimer cycle (e.g. PersistGridState
 * disk I/O on an account running an active Grid deploy), a brief network
 * blip, or ordinary event-loop jitter -- was enough to sever a perfectly
 * live connection, which the EA's own CheckBridgeWatchdog then reported as
 * "no bridge heartbeat ... while the socket reports connected". 2 doubles
 * the grace period (default ~6s) while staying comfortably under the EA's
 * own InpWatchdogDisconnectSec (15s default), so a truly dead terminal is
 * still caught, and TryReconnect still fires, well before the EA's local
 * watchdog would cancel pending orders on its own.
 */
const MISSED_HEARTBEAT_LIMIT = 2;

/**
 * Grace period after a terminal's INIT registers during which a missed
 * heartbeat never destroys its socket (PINGs still go out and
 * missedHeartbeats still counts, so a real recovery clears it normally --
 * this only suppresses the kill).
 *
 * A freshly cloned terminal's VERY FIRST boot triggers MetaEditor's one-time
 * "full recompilation" of the whole MQL5 tree (observed: 131 files, ~47s),
 * which blocks the EA's entire event loop -- no OnTick, no OnTimer, no PONG
 * -- for the whole compile. At the default 20s heartbeat interval that is
 * enough missed pings on its own to hit MISSED_HEARTBEAT_LIMIT, and the
 * bridge was destroying the socket out from under a terminal that was never
 * actually unhealthy, just busy compiling for the first and only time. This
 * showed up as "no live price (e.g. XAUUSD) right after adding an account,
 * then the terminal goes offline" -- the EA reconnects, re-syncs, and then
 * the SAME compile-driven stall racks up again.
 *
 * 180s gives roughly 4x the observed compile time without weakening the
 * watchdog for the steady-state case this guards everywhere else: a
 * terminal that is genuinely dead/hung well past its own startup still gets
 * caught the moment the grace window ends.
 */
const STARTUP_HEARTBEAT_GRACE_MS = 180_000;

/**
 * Hard ceiling on one terminal's unparsed read buffer.
 *
 * Messages are newline-delimited, so a peer that never sends a newline would
 * otherwise grow this string until the process dies -- taking every other
 * connected terminal's routing down with it. Comfortably above the largest
 * real frame: a MARKET_WATCH_SYMBOLS export of a few thousand symbol names is
 * still well under 100 KB.
 */
const MAX_LINE_BUFFER_BYTES = 1_000_000;

/**
 * How long a freshly accepted socket may stay silent before it must have
 * completed its INIT handshake. Without this, a connection that opens and
 * says nothing holds its slot forever.
 */
const INIT_HANDSHAKE_TIMEOUT_MS = 30_000;

interface TerminalConnection {
  socket: Socket;
  buffer: string;
  accountId?: string;
  broker?: string;
  /** Consecutive heartbeat intervals since the last PONG reply; reset to 0 on any PONG. See MISSED_HEARTBEAT_LIMIT. */
  missedHeartbeats: number;
  /** Cleared once INIT lands; fires and drops the socket if it never does. See INIT_HANDSHAKE_TIMEOUT_MS. */
  initTimer?: NodeJS.Timeout;
  /** Set when the INIT timeout already reported this socket, so its "close" isn't reported again. */
  handshakeDropped?: boolean;
  /** Its INIT named account 0 (no account logged in yet), so it was left unregistered. See registerTerminal. */
  awaitingLogin?: boolean;
  /** Date.now() when registerTerminal matched this socket to a real login. See STARTUP_HEARTBEAT_GRACE_MS. */
  registeredAt?: number;
}

/**
 * TCP server the MT5 EA(s) connect into as clients (127.0.0.1:5555,
 * loopback only). Messages are newline-delimited JSON. Multiple EA
 * instances -- one per MT5 terminal/account -- can be connected
 * simultaneously; each is identified by the `account_id` it sends in its
 * INIT handshake ({"action":"INIT","account_id":N,"broker":"..."}), which
 * must be the first message on a new connection. Everything after that is
 * routed (`sendToAccount`) or fanned out (`broadcastToAll`, Trade Copier
 * mode) by that account_id.
 *
 * If the listener itself fails (e.g. EADDRINUSE) it retries with
 * exponential backoff; a per-terminal disconnect just removes that one
 * entry from `active_terminals` and waits for its own reconnect.
 */
export class TcpBridgeServer {
  private server?: Server;

  /** account_id -> connection. This is the "active_terminals" registry (CLAUDE.md multi-account routing). */
  private readonly activeTerminals = new Map<string, TerminalConnection>();

  private messageHandler?: TcpMessageHandler;
  private connectedHandler?: TerminalConnectedHandler;
  private disconnectedHandler?: TerminalDisconnectedHandler;
  private handshakeDroppedHandler?: HandshakeDroppedHandler;
  private reconnectDelay = RECONNECT_BASE_DELAY_MS;
  private reconnectTimer?: NodeJS.Timeout;
  private heartbeatTimer?: NodeJS.Timeout;
  private stopped = false;

  onMessage(handler: TcpMessageHandler): void {
    this.messageHandler = handler;
  }

  onTerminalConnected(handler: TerminalConnectedHandler): void {
    this.connectedHandler = handler;
  }

  onTerminalDisconnected(handler: TerminalDisconnectedHandler): void {
    this.disconnectedHandler = handler;
  }

  onHandshakeDropped(handler: HandshakeDroppedHandler): void {
    this.handshakeDroppedHandler = handler;
  }

  start(): void {
    this.stopped = false;
    this.listen();
    this.startHeartbeat();
  }

  stop(): void {
    this.stopped = true;
    if (this.reconnectTimer) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = undefined;
    }
    if (this.heartbeatTimer) clearInterval(this.heartbeatTimer);
    for (const conn of this.activeTerminals.values()) {
      if (conn.initTimer) clearTimeout(conn.initTimer);
      conn.socket.destroy();
    }
    this.activeTerminals.clear();
    this.server?.close();
  }

  /** Forward a message to one specific terminal by account_id. Returns false if that terminal isn't connected. */
  sendToAccount(accountId: string, message: unknown): boolean {
    const conn = this.activeTerminals.get(accountId);
    if (!conn || conn.socket.destroyed) {
      logger.warn("Cannot send: terminal not connected", { accountId });
      return false;
    }
    conn.socket.write(`${JSON.stringify(message)}\n`);
    return true;
  }

  /**
   * Dispatches the same payload to every authenticated terminal
   * simultaneously. Nothing here rescales the payload per account:
   * EXECUTE_ORDER.volume is a literal lot size on every EA, so only
   * risk-percent payloads (the strategy deploys) land at a size appropriate
   * to each account.
   */
  broadcastToAll(message: unknown): number {
    let sent = 0;
    const line = `${JSON.stringify(message)}\n`;
    for (const conn of this.activeTerminals.values()) {
      if (conn.socket.destroyed) continue;
      conn.socket.write(line);
      sent++;
    }
    return sent;
  }

  isConnected(accountId?: string): boolean {
    if (accountId) {
      const conn = this.activeTerminals.get(accountId);
      return Boolean(conn && !conn.socket.destroyed);
    }
    return this.activeTerminals.size > 0;
  }

  listAccountIds(): string[] {
    return [...this.activeTerminals.keys()];
  }

  private listen(): void {
    this.server = createServer((socket) => this.handleEaConnection(socket));

    this.server.on("error", (err: NodeJS.ErrnoException) => {
      logger.error("TCP server error", { error: err.message, code: err.code });
      this.scheduleRestart();
    });

    this.server.listen(config.tcp.port, config.tcp.host, () => {
      this.reconnectDelay = RECONNECT_BASE_DELAY_MS;
      logger.info("TCP bridge listening", { host: config.tcp.host, port: config.tcp.port });
    });
  }

  /**
   * EA Safety/Bridge Safety disconnect watchdog (CLAUDE.md Phase 6): pings
   * every registered terminal every config.heartbeat.intervalMs (default
   * 3s, matching WsRelayServer's own WSS heartbeat cadence) and destroys
   * the socket of any terminal that goes MISSED_HEARTBEAT_LIMIT consecutive
   * intervals without a PONG -- a silently dead TCP connection (no
   * close/error event, just a black hole) would otherwise sit in
   * active_terminals forever, forwarding commands into the void. Destroying
   * the socket fires its own "close" handler, which unregisters the
   * terminal and lets the EA's own ConnectBridge/TryReconnect loop
   * re-establish a fresh connection.
   */
  private startHeartbeat(): void {
    this.heartbeatTimer = setInterval(() => {
      for (const [accountId, conn] of this.activeTerminals) {
        if (conn.socket.destroyed) continue;
        if (conn.missedHeartbeats >= MISSED_HEARTBEAT_LIMIT) {
          // A terminal's first-ever boot can block its whole event loop in
          // MetaEditor's one-time full recompilation (see
          // STARTUP_HEARTBEAT_GRACE_MS) -- missed PONGs during that window
          // are the compile, not a dead link. Still counted (missedHeartbeats
          // keeps incrementing and a real recovery still resets it to 0 on
          // PONG) and still logged, just not killed, so a terminal that is
          // ACTUALLY hung past its own startup is caught the moment the
          // grace window ends rather than being masked forever.
          const withinStartupGrace =
            conn.registeredAt !== undefined && Date.now() - conn.registeredAt < STARTUP_HEARTBEAT_GRACE_MS;
          if (withinStartupGrace) {
            logger.warn("Missed heartbeat from a terminal still inside its startup grace window; not disconnecting", {
              accountId,
              missedHeartbeats: conn.missedHeartbeats,
            });
          } else {
            logger.warn("Terminating unresponsive EA terminal (missed heartbeat)", {
              accountId,
              missedHeartbeats: conn.missedHeartbeats,
            });
            conn.socket.destroy();
            continue;
          }
        }
        conn.missedHeartbeats++;
        conn.socket.write(`${JSON.stringify({ type: "PING" })}\n`);
      }
    }, config.heartbeat.intervalMs);
  }

  private scheduleRestart(): void {
    if (this.stopped) return;
    // A failing listener can emit "error" repeatedly (EADDRINUSE retries, for
    // one). Overwriting reconnectTimer without clearing it left the earlier
    // timers running, so several listen() calls would stack up and race to
    // bind the same port. One restart may be in flight at a time.
    if (this.reconnectTimer) return;

    this.server?.close();
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = undefined;
      this.reconnectDelay = Math.min(this.reconnectDelay * 2, RECONNECT_MAX_DELAY_MS);
      this.listen();
    }, this.reconnectDelay);
  }

  private handleEaConnection(socket: Socket): void {
    // Phase 8 IP whitelist: rejected before any data is even read, so an
    // unlisted host can't reach the INIT handshake at all. Checked here
    // rather than at listen()/bind() time because the bridge may need to
    // accept EAs from more than one host (config.tcp.allowedIps), unlike
    // the single bind address config.tcp.host controls.
    if (!isIpAllowed(socket.remoteAddress, config.tcp.allowedIps)) {
      logger.warn("Rejected EA connection: remote address not in TCP_ALLOWED_IPS", {
        remoteAddress: socket.remoteAddress,
      });
      socket.destroy();
      this.handshakeDroppedHandler?.("rejected_ip");
      return;
    }

    const conn: TerminalConnection = { socket, buffer: "", missedHeartbeats: 0 };
    socket.setKeepAlive(true, 5000);
    socket.setNoDelay(true);
    logger.info("EA socket connected, awaiting INIT", {
      remoteAddress: socket.remoteAddress,
      remotePort: socket.remotePort,
    });

    conn.initTimer = setTimeout(() => {
      if (conn.accountId) return;
      // Counted here, not by the "close" that destroy() fires next.
      conn.handshakeDropped = true;
      socket.destroy();
      if (conn.awaitingLogin) {
        // Already reported once as awaiting_login. Its EA reconnects on its
        // own and sends a fresh INIT, by then usually with its real login.
        logger.info("Dropping EA socket whose terminal still has no account logged in; the EA will reconnect", {
          remoteAddress: socket.remoteAddress,
        });
        return;
      }
      logger.warn("Dropping EA socket that never completed the INIT handshake", {
        remoteAddress: socket.remoteAddress,
      });
      this.handshakeDroppedHandler?.("init_timeout");
    }, INIT_HANDSHAKE_TIMEOUT_MS);

    socket.on("data", (chunk) => this.handleData(conn, chunk));

    socket.on("close", () => {
      if (conn.initTimer) {
        clearTimeout(conn.initTimer);
        conn.initTimer = undefined;
      }
      if (conn.accountId) {
        const current = this.activeTerminals.get(conn.accountId);
        if (current?.socket === socket) {
          this.activeTerminals.delete(conn.accountId);
          this.disconnectedHandler?.(conn.accountId);
        }
        logger.warn("EA terminal disconnected", { accountId: conn.accountId });
      } else if (conn.awaitingLogin) {
        // Expected: the EA drops this socket itself once its login lands, and
        // reconnects to register under that login.
        logger.info("EA socket closed before its terminal logged in");
      } else {
        logger.warn("EA socket disconnected before INIT");
        if (!conn.handshakeDropped) this.handshakeDroppedHandler?.("closed_before_init");
      }
    });

    socket.on("error", (err) => {
      logger.warn("EA socket error", { accountId: conn.accountId, error: err.message });
    });
  }

  private handleData(conn: TerminalConnection, chunk: Buffer): void {
    conn.buffer += chunk.toString("utf8");

    // A peer streaming data with no newline in it would otherwise grow this
    // buffer without limit and take the whole bridge -- and therefore every
    // other terminal's routing -- down with it. Nothing legitimate reaches
    // this size, so the connection is unrecoverable rather than merely
    // behind: drop it and let the EA's own reconnect loop start clean.
    if (conn.buffer.length > MAX_LINE_BUFFER_BYTES) {
      logger.error("Dropping EA connection: unparsed buffer exceeded the maximum line size", {
        accountId: conn.accountId,
        bufferedBytes: conn.buffer.length,
      });
      conn.buffer = "";
      conn.socket.destroy();
      return;
    }

    let newlineIndex: number;
    while ((newlineIndex = conn.buffer.indexOf("\n")) >= 0) {
      const line = conn.buffer.slice(0, newlineIndex).trim();
      conn.buffer = conn.buffer.slice(newlineIndex + 1);
      if (line) this.parseAndEmit(conn, line);
    }
  }

  private parseAndEmit(conn: TerminalConnection, line: string): void {
    let message: unknown;
    try {
      message = JSON.parse(line);
    } catch {
      logger.warn("Discarding malformed message from EA", { raw: line.slice(0, 200) });
      return;
    }

    if (!conn.accountId) {
      if (isInitHandshake(message)) {
        this.registerTerminal(conn, message);
      } else if (!conn.awaitingLogin) {
        // The type only: one frame (a MARKET_WATCH_SYMBOLS export) can be ~100 KB.
        logger.warn("Discarding message from unregistered terminal (expected INIT first)", {
          type: frameTypeOf(message),
        });
      }
      // An awaiting-login EA keeps streaming its ACCOUNT_INFO/TICK/BASKET_STATUS
      // for account 0: dropped silently, there is no account to file them under.
      return;
    }

    if (isPong(message)) {
      conn.missedHeartbeats = 0;
      return;
    }

    this.messageHandler?.(conn.accountId, message);
  }

  private registerTerminal(conn: TerminalConnection, init: InitHandshake): void {
    const accountId = String(init.account_id).trim();
    if (!hasLoggedInAccount(accountId)) {
      // The EA starts before its terminal has finished logging in -- the
      // normal case for a terminal the bridge has just launched for a new
      // account -- and then reports account 0. Registering that would list a
      // phantom account "0" in the app, page "terminal 0 disconnected" the
      // moment the EA re-registers under its real login, and make two
      // terminals starting at once evict each other from the shared "0"
      // slot. So it stays unregistered: nothing is routed to it or relayed
      // from it. The EA drops and re-opens its socket by itself as soon as
      // its login changes (BridgeEA.mq5's PollSocket), and registers then;
      // the INIT timeout above still bounds a terminal that never logs in.
      if (!conn.awaitingLogin) {
        conn.awaitingLogin = true;
        logger.info("EA connected before its terminal logged in (account 0); waiting for it to register with its login", {
          accountId,
          broker: init.broker,
        });
        this.handshakeDroppedHandler?.("awaiting_login");
      }
      return;
    }
    const existing = this.activeTerminals.get(accountId);
    if (existing && existing.socket !== conn.socket) {
      logger.warn("Replacing existing terminal connection with new one", { accountId });
      existing.socket.destroy();
    }

    conn.accountId = accountId;
    conn.broker = init.broker;
    conn.registeredAt = Date.now();
    if (conn.initTimer) {
      clearTimeout(conn.initTimer);
      conn.initTimer = undefined;
    }
    this.activeTerminals.set(accountId, conn);
    logger.info("EA terminal authenticated", { accountId, broker: init.broker });
    this.connectedHandler?.(accountId, init.broker);
  }
}

interface InitHandshake {
  action: "INIT";
  account_id: number | string;
  broker: string;
}

function isInitHandshake(value: unknown): value is InitHandshake {
  const candidate = asRecord(value);
  if (!candidate) return false;
  return (
    candidate.action === "INIT" &&
    (typeof candidate.account_id === "number" || typeof candidate.account_id === "string") &&
    typeof candidate.broker === "string"
  );
}

/** The EA's heartbeat reply to our PING (see startHeartbeat) -- consumed here, never forwarded to messageHandler. */
function isPong(value: unknown): boolean {
  return asRecord(value)?.type === "PONG";
}

/**
 * False for the account_id an EA sends while its terminal has no account
 * logged in: login 0 (or empty), with or without an instance label
 * ("0:XGrid"). See BridgeEA.mq5's EaAccountId().
 */
export function hasLoggedInAccount(accountId: string): boolean {
  const login = accountId.split(":")[0].trim();
  return login !== "" && !/^0+$/.test(login);
}

/** A frame's `type` (or INIT-style `action`) for logging, without its payload. */
function frameTypeOf(message: unknown): string | undefined {
  const record = asRecord(message);
  const type = record?.type ?? record?.action;
  return typeof type === "string" ? type : undefined;
}
