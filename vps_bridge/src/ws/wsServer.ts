import { readFileSync } from "node:fs";
import { createServer as createHttpsServer, type Server as HttpsServer } from "node:https";
import { randomUUID } from "node:crypto";
import { WebSocketServer, WebSocket, type RawData } from "ws";
import { config } from "../config";
import { createLogger } from "../logger";
import { verifySignedEnvelope, type SignedEnvelope } from "../security/hmac";
import { NonceCache } from "../security/nonceCache";
import { validateEnvelopeShape, validatePayloadForType } from "../schemas/validator";
import type { AccountInfoPayload, DeployStrategyXPayload, MessageType } from "../schemas/types";
import { checkGridRisk } from "../risk/gridRiskGuard";

const logger = createLogger("wss");

interface ClientState {
  id: string;
  isAlive: boolean;
}

export interface MessageMeta {
  clientId: string;
  timestamp: number;
  /** Which MT5 terminal this command targets; undefined when `broadcast` is true or there's a single terminal. */
  accountId?: string;
  /** Trade Copier mode: fan this command out to every connected terminal. */
  broadcast: boolean;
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

  /** Balance from the last cached ACCOUNT_INFO per account_id, used by the DEPLOY_STRATEGY_X risk guard. */
  private readonly lastBalanceByAccount = new Map<string, number>();

  constructor() {
    this.httpsServer = createHttpsServer({
      cert: readFileSync(config.wss.tlsCertPath),
      key: readFileSync(config.wss.tlsKeyPath),
    });

    this.wss = new WebSocketServer({ server: this.httpsServer });
    this.wss.on("connection", (socket) => this.handleConnection(socket));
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
      const balance = (payload as Partial<AccountInfoPayload> | undefined)?.balance;
      if (typeof balance === "number") this.lastBalanceByAccount.set(accountId, balance);
    }
    const message = JSON.stringify({ type, accountId, payload, timestamp: Date.now() });
    for (const socket of this.clients.keys()) {
      if (socket.readyState === WebSocket.OPEN) {
        socket.send(message);
      }
    }
  }

  private handleConnection(socket: WebSocket): void {
    const id = randomUUID();
    this.clients.set(socket, { id, isAlive: true });
    logger.info("Client connected", { clientId: id });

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

    if (type === "DEPLOY_STRATEGY_X") {
      const gridPayload = envelope.payload as DeployStrategyXPayload;
      const riskCheck = checkGridRisk({
        totalRiskPercent: gridPayload.totalRiskPercent,
        accountBalance: accountId ? this.lastBalanceByAccount.get(accountId) : undefined,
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

    this.sendAck(socket, type);
    this.messageHandler?.(type, envelope.payload, { clientId, timestamp: envelope.timestamp, accountId, broadcast });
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
