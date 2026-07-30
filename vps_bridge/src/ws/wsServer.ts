import { readFileSync } from "node:fs";
import { createServer as createHttpsServer, type Server as HttpsServer } from "node:https";
import type { IncomingMessage } from "node:http";
import { randomUUID } from "node:crypto";
import { WebSocketServer, WebSocket, type RawData } from "ws";
import { config } from "../config";
import { createLogger } from "../logger";
import { verifySignedEnvelope, type SignedEnvelope } from "../security/hmac";
import { verifyAccessToken } from "../security/jwt";
import { NonceCache } from "../security/nonceCache";
import { validateEnvelopeShape, validatePayloadForType } from "../schemas/validator";
import type {
  AccountInfoPayload,
  BasketStatusPayload,
  DeployStrategyXPayload,
  ExecuteOrderPayload,
  MessageType,
  TickPayload,
} from "../schemas/types";
import { checkGridRisk } from "../risk/gridRiskGuard";
import { checkSlippage, pipSizeFromDigits } from "../risk/slippageGuard";
import { checkDrawdown } from "../risk/drawdownGuard";

const logger = createLogger("wss");

interface ClientState {
  id: string;
  isAlive: boolean;
  /** JWT `sub` claim of the paired device that authenticated this connection (see verifyAccessToken). */
  deviceId: string;
}

/** Request object as seen inside the `connection` event, after `verifyClient` has stamped it with the authenticated device id. */
interface AuthenticatedRequest extends IncomingMessage {
  deviceId?: string;
}

export interface MessageMeta {
  clientId: string;
  timestamp: number;
  /** Which MT5 terminal this command targets; undefined when `broadcast` is true or there's a single terminal. */
  accountId?: string;
  /** Trade Copier mode: fan this command out to every connected terminal. */
  broadcast: boolean;
  /** Bridge wall-clock time this message cleared HMAC/nonce/schema/risk validation, i.e. Phase 7's t_vps_received hop -- relay.ts forwards it on to the EA. */
  vpsReceivedMs: number;
}

export type MessageHandler = (type: MessageType, payload: unknown, meta: MessageMeta) => void;

export class WsRelayServer {
  private readonly httpsServer: HttpsServer;
  private readonly wss: WebSocketServer;
  private readonly clients = new Map<WebSocket, ClientState>();
  private readonly nonceCache = new NonceCache(config.hmac.maxSkewMs);
  private heartbeatTimer?: NodeJS.Timeout;
  private messageHandler?: MessageHandler;

  /**
   * The EA only sends ACCOUNT_INFO once, right when it connects (and again
   * on its own reconnects) -- not periodically. Without caching it, a
   * client that connects *after* that one-shot broadcast (e.g. the app
   * reconnecting, or a fresh install, while the EA's session is already
   * up) would never see any account data until the EA itself happens to
   * reconnect. Cache the latest snapshot per account_id and replay all of
   * them to every new client instead. Not done for TICK (arrives
   * constantly, no need) or TRADE_UPDATE (a one-off event log -- replaying
   * an old one on connect would misleadingly look like a brand new
   * fill/close).
   */
  private readonly lastAccountInfoByAccount = new Map<string, unknown>();

  /** Balance from the last cached ACCOUNT_INFO per account_id, used by the DEPLOY_STRATEGY_X risk guard and the drawdown guard. */
  private readonly lastBalanceByAccount = new Map<string, number>();

  /** Symbol point/digits from the last cached ACCOUNT_INFO per account_id, used by the max-slippage guard to size a pip. */
  private readonly lastSymbolMetaByAccount = new Map<string, { point: number; digits: number }>();

  /** Latest TICK (bid/ask for whichever symbol it was reported for) per account_id, used by the max-slippage guard. */
  private readonly lastTickByAccount = new Map<string, { symbol: string; bid: number; ask: number }>();

  /** Latest BASKET_STATUS.totalFloatingPnl per account_id, used by the max-drawdown guard. */
  private readonly lastFloatingPnlByAccount = new Map<string, number>();

  constructor() {
    this.httpsServer = createHttpsServer({
      cert: readFileSync(config.wss.tlsCertPath),
      key: readFileSync(config.wss.tlsKeyPath),
      minVersion: config.wss.tlsMinVersion,
    });

    this.wss = new WebSocketServer({
      server: this.httpsServer,
      // Phase 8: JWT bearer-token auth gates the handshake itself, before
      // the WS upgrade completes -- a missing/invalid/expired token gets a
      // real HTTP 401, the socket never opens. Per-message HMAC signing
      // (verifySignedEnvelope below) still runs unconditionally on every
      // message after that; this only answers "is this a paired device".
      verifyClient: (info, callback) => {
        const header = info.req.headers.authorization;
        const token = header?.startsWith("Bearer ") ? header.slice("Bearer ".length) : undefined;
        const result = verifyAccessToken(token, config.auth.jwtSecret, config.auth.issuer, config.auth.audience);
        if (!result.valid) {
          logger.warn("Rejected WSS handshake: JWT auth failed", { reason: result.reason });
          callback(false, 401, "Unauthorized");
          return;
        }
        (info.req as AuthenticatedRequest).deviceId = result.claims!.sub;
        callback(true);
      },
    });
    this.wss.on("connection", (socket, request) => this.handleConnection(socket, request as AuthenticatedRequest));
    this.wss.on("error", (err) => logger.error("WebSocketServer error", { error: err.message }));
  }

  onMessage(handler: MessageHandler): void {
    this.messageHandler = handler;
  }

  start(): void {
    this.httpsServer.listen(config.wss.port, () => {
      logger.info("WSS server listening", { port: config.wss.port });
    });
    this.startHeartbeat();
  }

  stop(): void {
    if (this.heartbeatTimer) clearInterval(this.heartbeatTimer);
    for (const socket of this.clients.keys()) socket.terminate();
    this.clients.clear();
    this.wss.close();
    this.httpsServer.close();
  }

  /**
   * Push a message down to every connected Android client (e.g.
   * TRADE_UPDATE/ACCOUNT_INFO/TICK/BASKET_STATUS relayed from an EA).
   * `accountId` tags which terminal the broadcast originated from so
   * multi-account clients can filter/route it to the right account's UI.
   */
  broadcast(type: MessageType, payload: unknown, accountId: string): void {
    if (type === "ACCOUNT_INFO") {
      this.lastAccountInfoByAccount.set(accountId, payload);
      const info = payload as Partial<AccountInfoPayload> | undefined;
      if (typeof info?.balance === "number") this.lastBalanceByAccount.set(accountId, info.balance);
      const symbol = info?.symbol;
      if (symbol && typeof symbol.point === "number" && typeof symbol.digits === "number") {
        this.lastSymbolMetaByAccount.set(accountId, { point: symbol.point, digits: symbol.digits });
      }
    } else if ((type as string) === "TICK") {
      // TICK is EA-originated only (never sent by the app), so it isn't a
      // member of the app-facing MessageType union -- see TickPayload's doc
      // comment in schemas/types.ts.
      const tick = payload as Partial<TickPayload> | undefined;
      if (typeof tick?.symbol === "string" && typeof tick.bid === "number" && typeof tick.ask === "number") {
        this.lastTickByAccount.set(accountId, { symbol: tick.symbol, bid: tick.bid, ask: tick.ask });
      }
    } else if ((type as string) === "BASKET_STATUS") {
      // Same EA-originated-only caveat as TICK above.
      const status = payload as Partial<BasketStatusPayload> | undefined;
      if (typeof status?.totalFloatingPnl === "number") {
        this.lastFloatingPnlByAccount.set(accountId, status.totalFloatingPnl);
      }
    }
    const message = JSON.stringify({ type, accountId, payload, timestamp: Date.now() });
    for (const socket of this.clients.keys()) {
      if (socket.readyState === WebSocket.OPEN) {
        socket.send(message);
      }
    }
  }

  private handleConnection(socket: WebSocket, request: AuthenticatedRequest): void {
    const id = randomUUID();
    const deviceId = request.deviceId ?? "unknown";
    this.clients.set(socket, { id, isAlive: true, deviceId });
    logger.info("Client connected", { clientId: id, deviceId });

    for (const [accountId, payload] of this.lastAccountInfoByAccount) {
      socket.send(JSON.stringify({ type: "ACCOUNT_INFO", accountId, payload, timestamp: Date.now() }));
    }

    socket.on("pong", () => {
      const state = this.clients.get(socket);
      if (state) state.isAlive = true;
    });

    socket.on("message", (data) => this.handleMessage(socket, id, data));

    socket.on("close", () => {
      this.clients.delete(socket);
      logger.info("Client disconnected", { clientId: id });
    });

    socket.on("error", (err) => {
      logger.warn("Client socket error", { clientId: id, error: err.message });
    });
  }

  private handleMessage(socket: WebSocket, clientId: string, data: RawData): void {
    let parsed: unknown;
    try {
      parsed = JSON.parse(data.toString());
    } catch {
      this.sendError(socket, "INVALID_JSON", "Message is not valid JSON");
      return;
    }

    const envelopeCheck = validateEnvelopeShape(parsed);
    if (!envelopeCheck.valid) {
      this.sendError(socket, "INVALID_ENVELOPE", envelopeCheck.errors?.join("; "));
      return;
    }

    const envelope = parsed as SignedEnvelope;

    if (this.nonceCache.has(envelope.nonce)) {
      this.sendError(socket, "REPLAY_DETECTED", "Nonce has already been used");
      logger.warn("Rejected message: replay detected", { clientId, nonce: envelope.nonce });
      return;
    }

    const verification = verifySignedEnvelope(config.hmac.secret, envelope, config.hmac.maxSkewMs);
    if (!verification.valid) {
      this.sendError(socket, "SIGNATURE_INVALID", verification.reason);
      logger.warn("Rejected message: signature verification failed", {
        clientId,
        reason: verification.reason,
      });
      return;
    }
    this.nonceCache.add(envelope.nonce);

    const type = envelope.type as MessageType;
    const payloadCheck = validatePayloadForType(type, envelope.payload);
    if (!payloadCheck.valid) {
      this.sendError(socket, "INVALID_PAYLOAD", payloadCheck.errors?.join("; "));
      return;
    }

    const broadcast = envelope.broadcast === true;
    const accountId = envelope.accountId;
    const accountBalance = accountId ? this.lastBalanceByAccount.get(accountId) : undefined;

    // Maximum Drawdown & Position Limits (CLAUDE.md Phase 6): hard-blocks
    // new trades and grid deploys once floating drawdown exceeds the
    // configured ceiling, independent of the per-order/per-grid risk
    // guards below. Checked first so a drawdown-blocked account never
    // falls through to the (cheaper to satisfy) grid/slippage checks.
    if (type === "EXECUTE_ORDER" || type === "DEPLOY_STRATEGY_X") {
      const drawdownCheck = checkDrawdown({
        floatingPnl: accountId ? this.lastFloatingPnlByAccount.get(accountId) : undefined,
        accountBalance,
      });
      if (!drawdownCheck.allowed) {
        this.sendError(socket, "DRAWDOWN_LIMIT_EXCEEDED", drawdownCheck.reason);
        logger.warn("Rejected message: drawdown guard tripped", { clientId, type, reason: drawdownCheck.reason });
        return;
      }
    }

    if (type === "DEPLOY_STRATEGY_X") {
      const gridPayload = envelope.payload as DeployStrategyXPayload;
      const riskCheck = checkGridRisk({
        totalRiskPercent: gridPayload.totalRiskPercent,
        accountBalance,
      });
      if (!riskCheck.allowed) {
        this.sendError(socket, "GRID_RISK_EXCEEDED", riskCheck.reason);
        logger.warn("Rejected DEPLOY_STRATEGY_X: grid risk guard tripped", {
          clientId,
          reason: riskCheck.reason,
        });
        return;
      }
    }

    if (type === "EXECUTE_ORDER") {
      // Bridge Safety Rule (CLAUDE.md Phase 6): reject if the client's
      // submitted price has drifted too far from the broker's live tick.
      // Only meaningful when the cached tick is for the SAME symbol the
      // order targets -- the EA's TICK broadcasts are for its one attached
      // chart symbol only (see TickPayload's doc comment), so a mismatch
      // just means no live reference price is available yet and the check
      // is skipped rather than compared against the wrong symbol's price.
      const orderPayload = envelope.payload as ExecuteOrderPayload;
      const tick = accountId ? this.lastTickByAccount.get(accountId) : undefined;
      const symbolMeta = accountId ? this.lastSymbolMetaByAccount.get(accountId) : undefined;
      const tickMatchesSymbol = tick?.symbol === orderPayload.symbol;
      const slippageCheck = checkSlippage({
        submittedPrice: orderPayload.price,
        currentBid: tickMatchesSymbol ? tick?.bid : undefined,
        currentAsk: tickMatchesSymbol ? tick?.ask : undefined,
        pipSize: symbolMeta ? pipSizeFromDigits(symbolMeta.point, symbolMeta.digits) : undefined,
      });
      if (!slippageCheck.allowed) {
        this.sendError(socket, "SLIPPAGE_EXCEEDED", slippageCheck.reason);
        logger.warn("Rejected EXECUTE_ORDER: slippage guard tripped", { clientId, reason: slippageCheck.reason });
        return;
      }
    }

    this.sendAck(socket, type);
    this.messageHandler?.(type, envelope.payload, {
      clientId,
      timestamp: envelope.timestamp,
      accountId,
      broadcast,
      vpsReceivedMs: Date.now(),
    });
  }

  private sendAck(socket: WebSocket, type: MessageType): void {
    if (socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify({ type: "ACK", ackType: type, timestamp: Date.now() }));
    }
  }

  private sendError(socket: WebSocket, code: string, detail?: string): void {
    if (socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify({ type: "ERROR", code, detail, timestamp: Date.now() }));
    }
  }

  /** Pings every client every heartbeat interval; terminates anyone that missed the previous pong. */
  private startHeartbeat(): void {
    this.heartbeatTimer = setInterval(() => {
      for (const [socket, state] of this.clients) {
        if (!state.isAlive) {
          logger.warn("Terminating unresponsive client", { clientId: state.id });
          socket.terminate();
          this.clients.delete(socket);
          continue;
        }
        state.isAlive = false;
        socket.ping();
      }
    }, config.heartbeat.intervalMs);
  }
}
