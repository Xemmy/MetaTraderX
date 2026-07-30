import { createConnection, type Socket } from "node:net";

/**
 * Test double for the MT5 side of the wire protocol described in
 * mt5_ea/BridgeEA.mq5's header comment.
 *
 * Naming note: vps_bridge/src/tcp/tcpBridge.ts is the TCP *server* -- real
 * MT5 EAs connect into it as clients (127.0.0.1:5555). So "mocking the MT5
 * socket" for a test means playing the *client* role against a real
 * `TcpBridgeServer` under test, not standing up another server. This class
 * does that: it opens a socket to the bridge, sends the same flat INIT
 * handshake BridgeEA.mq5 sends, and lets a test script canned
 * TRADE_UPDATE/ACCOUNT_INFO/BASKET_STATUS responses -- including simulated
 * fills, rejections, broker slippage, and latency spikes -- without ever
 * needing a real MT5 terminal.
 */
export class MockMt5Terminal {
  private socket?: Socket;
  private buffer = "";
  private messageHandlers: Array<(message: Record<string, unknown>) => void> = [];

  readonly received: Array<Record<string, unknown>> = [];

  constructor(
    private readonly opts: {
      host?: string;
      port: number;
      accountId: string | number;
      broker?: string;
    }
  ) {}

  /** Opens the TCP connection and immediately sends the INIT handshake, mirroring BridgeEA.mq5's OnInit/ConnectBridge. */
  connect(): Promise<void> {
    return new Promise((resolve, reject) => {
      const socket = createConnection({ host: this.opts.host ?? "127.0.0.1", port: this.opts.port }, () => {
        this.sendInit();
        resolve();
      });
      socket.once("error", reject);
      socket.on("data", (chunk) => this.handleData(chunk));
      this.socket = socket;
    });
  }

  close(): void {
    this.socket?.destroy();
  }

  /** Registers a callback fired for every parsed inbound {type, payload} envelope (i.e. commands the bridge forwarded to this "EA"). */
  onMessage(handler: (message: Record<string, unknown>) => void): void {
    this.messageHandlers.push(handler);
  }

  /** Blocks until at least `count` messages have been received, or `timeoutMs` elapses. */
  async waitForMessages(count: number, timeoutMs = 2000): Promise<void> {
    const start = Date.now();
    while (this.received.length < count) {
      if (Date.now() - start > timeoutMs) {
        throw new Error(`Timed out waiting for ${count} message(s); received ${this.received.length}`);
      }
      await sleep(5);
    }
  }

  private sendInit(): void {
    this.writeLine({ action: "INIT", account_id: this.opts.accountId, broker: this.opts.broker ?? "MockBroker" });
  }

  sendAccountInfo(overrides: Partial<Record<string, unknown>> = {}): void {
    this.writeEnvelope("ACCOUNT_INFO", {
      broker: this.opts.broker ?? "MockBroker",
      accountId: String(this.opts.accountId),
      balance: 10000,
      equity: 10000,
      currency: "USD",
      leverage: 100,
      server: "Mock-Demo",
      ...overrides,
    });
  }

  /**
   * Simulates a successful fill for an EXECUTE_ORDER/grid leg: `slippagePips`
   * shifts the reported fill price away from `requestedPrice` (broker
   * slippage) and `latencyMs` delays the TRADE_UPDATE the same way a slow
   * OrderSendAsync round-trip would, both purely for the test to assert on --
   * this class never actually waits `latencyMs` before resolving, it only
   * reports that value in the payload like the real EA does (see
   * BridgeEA.mq5's RecordPendingEntrySubmit/TakePendingEntryLatency).
   */
  simulateFill(
    orderId: string,
    opts: {
      ticket?: number;
      requestedPrice: number;
      volume: number;
      side: "BUY" | "SELL";
      slippagePips?: number;
      pipSize?: number;
      tranche?: string;
      latencyMs?: number;
      /** Phase 7 end-to-end execution trace fields (see schemas/types.ts's TradeUpdatePayload) -- omitted entirely unless explicitly passed here, same opt-in shape as the real EA. */
      trace?: {
        tMobileSentMs: number;
        tVpsReceivedMs: number;
        tEaReceivedMs: number;
        tBrokerFilledMs: number;
        executionLatencyMs: number;
      };
    }
  ): void {
    const slippage = (opts.slippagePips ?? 0) * (opts.pipSize ?? 0.0001);
    const direction = opts.side === "BUY" ? 1 : -1;
    const fillPrice = opts.requestedPrice + slippage * direction;

    this.writeEnvelope("TRADE_UPDATE", {
      orderId,
      ticket: opts.ticket ?? Math.floor(Math.random() * 1_000_000),
      status: "FILLED",
      price: fillPrice,
      volume: opts.volume,
      timestamp: Date.now(),
      tranche: opts.tranche,
      profit: 0,
      commission: 0,
      swap: 0,
      latencyMs: opts.latencyMs ?? 0,
      ...(opts.trace ?? {}),
    });
  }

  /** Simulates the EA's own hard rejection path (e.g. missing SL, AutoTrading disabled, unknown symbol) -- see BridgeEA.mq5's SendTradeUpdate(orderId, 0, "REJECTED", 0, 0) calls. */
  simulateRejection(orderId: string, _reason?: string): void {
    this.writeEnvelope("TRADE_UPDATE", {
      orderId,
      ticket: 0,
      status: "REJECTED",
      price: 0,
      volume: 0,
      timestamp: Date.now(),
    });
  }

  /** Simulates a fill arriving much later than normal (e.g. a broker latency spike or a requote retry loop) purely by reporting an inflated latencyMs -- see simulateFill's doc comment for why this doesn't literally wait. */
  simulateLatencySpike(orderId: string, opts: { requestedPrice: number; volume: number; side: "BUY" | "SELL"; latencyMs: number }): void {
    this.simulateFill(orderId, { ...opts, latencyMs: opts.latencyMs });
  }

  sendTick(symbol: string, bid: number, ask: number, spreadPoints: number): void {
    this.writeEnvelope("TICK", { symbol, bid, ask, spreadPoints, timestamp: Date.now() });
  }

  sendBasketStatus(overrides: Partial<Record<string, unknown>> = {}): void {
    this.writeEnvelope("BASKET_STATUS", {
      totalFloatingPnl: 0,
      breakevenEnabled: false,
      breakevenLocked: false,
      positions: [],
      timestamp: Date.now(),
      ...overrides,
    });
  }

  private writeEnvelope(type: string, payload: Record<string, unknown>): void {
    this.writeLine({ type, payload });
  }

  private writeLine(obj: Record<string, unknown>): void {
    this.socket?.write(`${JSON.stringify(obj)}\n`);
  }

  private handleData(chunk: Buffer): void {
    this.buffer += chunk.toString("utf8");
    let nl: number;
    while ((nl = this.buffer.indexOf("\n")) >= 0) {
      const line = this.buffer.slice(0, nl).trim();
      this.buffer = this.buffer.slice(nl + 1);
      if (!line) continue;
      try {
        const message = JSON.parse(line) as Record<string, unknown>;
        this.received.push(message);
        for (const handler of this.messageHandlers) handler(message);
      } catch {
        // Not JSON -- ignore, same as a real EA would discard garbage on the wire.
      }
    }
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
