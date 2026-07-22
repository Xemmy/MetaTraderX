import { createServer, type Server, type Socket } from "node:net";
import { config } from "../config";
import { createLogger } from "../logger";

const logger = createLogger("tcp");

export type TcpMessageHandler = (message: unknown) => void;

const RECONNECT_BASE_DELAY_MS = 1000;
const RECONNECT_MAX_DELAY_MS = 15000;

/**
 * TCP server the MT5 EA connects into as a client (127.0.0.1:5555, loopback
 * only). Messages are newline-delimited JSON. If the listener itself fails
 * (e.g. EADDRINUSE) it retries with exponential backoff; if the EA drops
 * its connection, a new one is simply accepted when the EA reconnects.
 */
export class TcpBridgeServer {
  private server?: Server;
  private eaSocket?: Socket;
  private buffer = "";
  private messageHandler?: TcpMessageHandler;
  private reconnectDelay = RECONNECT_BASE_DELAY_MS;
  private reconnectTimer?: NodeJS.Timeout;
  private stopped = false;

  onMessage(handler: TcpMessageHandler): void {
    this.messageHandler = handler;
  }

  start(): void {
    this.stopped = false;
    this.listen();
  }

  stop(): void {
    this.stopped = true;
    if (this.reconnectTimer) clearTimeout(this.reconnectTimer);
    this.eaSocket?.destroy();
    this.server?.close();
  }

  /** Forward a message to the connected EA. Returns false if no EA is currently connected. */
  send(message: unknown): boolean {
    if (!this.eaSocket || this.eaSocket.destroyed) {
      logger.warn("Cannot send to EA: no active connection");
      return false;
    }
    this.eaSocket.write(`${JSON.stringify(message)}\n`);
    return true;
  }

  isConnected(): boolean {
    return Boolean(this.eaSocket && !this.eaSocket.destroyed);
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

  private scheduleRestart(): void {
    if (this.stopped) return;
    this.server?.close();
    this.reconnectTimer = setTimeout(() => {
      this.reconnectDelay = Math.min(this.reconnectDelay * 2, RECONNECT_MAX_DELAY_MS);
      this.listen();
    }, this.reconnectDelay);
  }

  private handleEaConnection(socket: Socket): void {
    if (this.eaSocket && !this.eaSocket.destroyed) {
      logger.warn("Replacing existing EA connection with new one");
      this.eaSocket.destroy();
    }

    this.eaSocket = socket;
    this.buffer = "";
    socket.setKeepAlive(true, 5000);
    socket.setNoDelay(true);
    logger.info("EA connected", { remoteAddress: socket.remoteAddress, remotePort: socket.remotePort });

    socket.on("data", (chunk) => this.handleData(chunk));

    socket.on("close", () => {
      logger.warn("EA disconnected");
      if (this.eaSocket === socket) this.eaSocket = undefined;
    });

    socket.on("error", (err) => {
      logger.warn("EA socket error", { error: err.message });
    });
  }

  private handleData(chunk: Buffer): void {
    this.buffer += chunk.toString("utf8");
    let newlineIndex: number;
    while ((newlineIndex = this.buffer.indexOf("\n")) >= 0) {
      const line = this.buffer.slice(0, newlineIndex).trim();
      this.buffer = this.buffer.slice(newlineIndex + 1);
      if (line) this.parseAndEmit(line);
    }
  }

  private parseAndEmit(line: string): void {
    try {
      const message = JSON.parse(line);
      this.messageHandler?.(message);
    } catch {
      logger.warn("Discarding malformed message from EA", { raw: line.slice(0, 200) });
    }
  }
}
