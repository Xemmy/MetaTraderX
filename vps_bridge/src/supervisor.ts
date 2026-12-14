import { spawn, ChildProcess } from "child_process";
import * as fs from "fs";
import * as path from "path";
import { createLogger } from "./logger";
import { envString } from "./utils/envString";

const logger = createLogger("supervisor");

const POLL_INTERVAL_MS = 2000;
const KILL_GRACE_MS = 3000;
/** Delay before respawning a crashed bridge -- long enough for its sockets to release the ports. */
const CRASH_RESTART_DELAY_MS = 3000;
/** At most this many crash restarts inside CRASH_RESTART_WINDOW_MS, so a crash-on-boot can't loop forever. */
const MAX_CRASH_RESTARTS = 5;
const CRASH_RESTART_WINDOW_MS = 10 * 60 * 1000;

/**
 * Whether a crashed bridge may be respawned, given when earlier crash
 * restarts happened. Pure so the cap is unit-testable without spawning.
 * Returns the restart history to keep (only the ones still inside the
 * window), with `now` appended when a restart is allowed.
 */
export function decideCrashRestart(
  previous: readonly number[],
  now: number,
  maxRestarts = MAX_CRASH_RESTARTS,
  windowMs = CRASH_RESTART_WINDOW_MS
): { restart: boolean; history: number[] } {
  const recent = previous.filter((t) => now - t < windowMs);
  if (recent.length >= maxRestarts) return { restart: false, history: recent };
  return { restart: true, history: [...recent, now] };
}

export type BridgeControlCommand = "RESTART" | "STOP" | "START";

export interface ControlFilePayload {
  command: BridgeControlCommand;
  requestId: string;
  requestedAt: number;
}

export type BridgeState = "RUNNING" | "STOPPED" | "RESTARTING";

/**
 * Thin process supervisor for vps_bridge, driven by mt5_ea's on-chart
 * Control Panel (see mt5_ea/ControlPanel.mqh).
 *
 * mt5_ea and vps_bridge run as two separate OS processes on the same VPS
 * (the EA talks to the bridge over 127.0.0.1:5555). MQL5 has no supported
 * way to control another process directly -- that would require DLL
 * imports, which this codebase deliberately has none of -- so the Control
 * Panel instead writes a small JSON command file to MetaTrader's shared
 * Common\Files folder, and this supervisor, which owns spawning/killing the
 * actual bridge process (dist/index.js), polls that file and acts on it.
 *
 * This is deliberately the process registered as the long-running service/
 * Scheduled Task now (see scripts/setup-windows.ps1's -RegisterStartupTask);
 * `npm start` (running dist/index.js directly, no remote control) still
 * works standalone for anyone who doesn't want this.
 *
 * Control file (EA -> supervisor):
 *   {"command": "RESTART" | "STOP" | "START", "requestId": string, "requestedAt": number}
 * Status file (supervisor -> EA, read-back only):
 *   {"state": "RUNNING" | "STOPPED" | "RESTARTING", "lastCommand": string | null, "asOf": number}
 *
 * The EA never deletes the control file (a single FileWrite per click is
 * simpler on the MQL5 side than a write-then-delete round trip), so every
 * poll would otherwise re-read the same command forever. Dedup is by
 * `requestId`, kept in memory only -- a supervisor restart naturally
 * re-reads whatever command is sitting there, which is the same "replay the
 * last known instruction" behavior a fresh boot already has, not a new edge
 * case to guard against.
 */

/**
 * Parses and validates one control-file read. Returns null on anything
 * malformed rather than throwing -- a half-written file caught mid-FileWrite
 * on the EA side is an expected steady-state occurrence, not an error, same
 * fail-open stance this codebase already takes on other EA-originated data
 * (see wsServer.ts's `asRecord`).
 */
export function parseControlFile(raw: string): ControlFilePayload | null {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return null;
  }
  if (typeof parsed !== "object" || parsed === null) return null;
  const candidate = parsed as Record<string, unknown>;
  const command = candidate.command;
  const requestId = candidate.requestId;
  const requestedAt = candidate.requestedAt;
  if (
    (command === "RESTART" || command === "STOP" || command === "START") &&
    typeof requestId === "string" &&
    requestId.length > 0 &&
    typeof requestedAt === "number"
  ) {
    return { command, requestId, requestedAt };
  }
  return null;
}

/**
 * MetaTrader's shared Common\Files folder -- the one location every
 * terminal instance (and this supervisor) can agree on without needing to
 * know which specific terminal/data-folder is running. Falls back to a
 * local directory when APPDATA isn't set (non-Windows dev/test), the same
 * way vps_bridge's other file-backed features fall back to `./data`.
 */
export function defaultCommonFilesDir(env: NodeJS.ProcessEnv = process.env): string {
  if (env.APPDATA) {
    // Always a Windows path regardless of which OS this happens to run/test
    // on -- path.win32.join (not the host-dependent `path.join`) is what
    // keeps this deterministic when tested on POSIX.
    return path.win32.join(env.APPDATA, "MetaQuotes", "Terminal", "Common", "Files");
  }
  return path.join(process.cwd(), "data", "bridge-control");
}

export interface BridgeSupervisorOptions {
  controlFilePath?: string;
  statusFilePath?: string;
  bridgeEntry?: string;
  pollIntervalMs?: number;
}

/** Same control/status file resolution BridgeSupervisor's constructor uses, exposed so other code (wsServer.ts) can write/read them without instantiating a supervisor. */
export function resolveControlFilePath(): string {
  return envString("BRIDGE_CONTROL_FILE") ?? path.join(defaultCommonFilesDir(), "MTX_BridgeControl.json");
}
export function resolveStatusFilePath(): string {
  return envString("BRIDGE_STATUS_FILE") ?? path.join(defaultCommonFilesDir(), "MTX_BridgeStatus.json");
}

/**
 * Writes one bridge control command, the same JSON shape
 * mt5_ea/ControlPanel.mqh's CpWriteBridgeControlCommand writes and
 * BridgeSupervisor.pollControlFile reads. Lets the app's own
 * RESTART_BRIDGE/STOP_BRIDGE/START_BRIDGE (wsServer.ts) drive the exact
 * same mechanism as the EA's on-chart buttons, without this process (the
 * bridge itself) needing to kill or relaunch anything -- that is the
 * external supervisor process's job, polling this file on its own
 * interval. The requestId is tagged `app-...` (distinct from the EA
 * panel's numeric `<login>-<tick>` format) only so an app-originated
 * command is identifiable by eye in the supervisor's log; parseControlFile
 * does not care about its shape beyond non-empty.
 */
export function writeControlCommand(command: BridgeControlCommand, filePath: string = resolveControlFilePath()): void {
  const requestId = `app-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
  const payload: ControlFilePayload = { command, requestId, requestedAt: Date.now() };
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  fs.writeFileSync(filePath, JSON.stringify(payload));
}

/**
 * Reads back the supervisor's own status file (same one
 * mt5_ea/ControlPanel.mqh's UpdateControlPanelStatus polls), so a caller
 * can tell "a supervisor is actually running and will act on this" from
 * "nothing is polling this file" the same way the EA panel does -- a
 * plain `npm start` (no supervisor) never writes this file at all.
 * `maxAgeMs` mirrors the EA panel's CP_SUPERVISOR_GRACE_MS: a status file
 * older than that is treated as stale (supervisor process died without
 * writing STOPPED, e.g. killed -9) rather than trusted.
 */
export function readStatus(
  filePath: string = resolveStatusFilePath(),
  maxAgeMs = 15000
): { state: BridgeState; lastCommand: string | null; asOf: number } | null {
  let raw: string;
  try {
    raw = fs.readFileSync(filePath, "utf8");
  } catch {
    return null;
  }
  try {
    const parsed = JSON.parse(raw) as { state?: unknown; lastCommand?: unknown; asOf?: unknown };
    if (
      (parsed.state === "RUNNING" || parsed.state === "STOPPED" || parsed.state === "RESTARTING") &&
      typeof parsed.asOf === "number"
    ) {
      if (Date.now() - parsed.asOf > maxAgeMs) return null;
      return { state: parsed.state, lastCommand: typeof parsed.lastCommand === "string" ? parsed.lastCommand : null, asOf: parsed.asOf };
    }
  } catch {
    // malformed -- treated the same as missing
  }
  return null;
}

export class BridgeSupervisor {
  private readonly controlFilePath: string;
  private readonly statusFilePath: string;
  private readonly bridgeEntry: string;
  private readonly pollIntervalMs: number;
  private child: ChildProcess | null = null;
  private lastRequestId: string | null = null;
  private pollTimer?: NodeJS.Timeout;
  /** True while a STOP/RESTART/shutdown is taking the bridge down on purpose -- that exit is not a crash. */
  private stopping = false;
  /** False after a STOP until a START/RESTART: a stopped bridge must stay stopped. */
  private wanted = true;
  private crashRestarts: number[] = [];
  private restartTimer?: NodeJS.Timeout;

  constructor(options: BridgeSupervisorOptions = {}) {
    const dir = defaultCommonFilesDir();
    this.controlFilePath = options.controlFilePath ?? envString("BRIDGE_CONTROL_FILE") ?? path.join(dir, "MTX_BridgeControl.json");
    this.statusFilePath = options.statusFilePath ?? envString("BRIDGE_STATUS_FILE") ?? path.join(dir, "MTX_BridgeStatus.json");
    this.bridgeEntry = options.bridgeEntry ?? path.join(__dirname, "index.js");
    this.pollIntervalMs = options.pollIntervalMs ?? POLL_INTERVAL_MS;
  }

  start(): void {
    this.spawnBridge();
    this.pollTimer = setInterval(() => this.pollControlFile(), this.pollIntervalMs);
    process.on("SIGINT", () => void this.shutdown());
    process.on("SIGTERM", () => void this.shutdown());
  }

  private spawnBridge(): void {
    if (this.child) return;
    logger.info("Starting vps_bridge", { entry: this.bridgeEntry });
    const child = spawn(process.execPath, [this.bridgeEntry], { stdio: "inherit" });
    this.child = child;
    child.on("exit", (code, signal) => {
      logger.warn("vps_bridge exited", { code, signal });
      if (this.child !== child) return;
      this.child = null;
      this.writeStatus("STOPPED");
      if (!this.stopping && this.wanted && code !== 0) this.scheduleCrashRestart(code, signal);
    });
    this.writeStatus("RUNNING");
  }

  /**
   * The bridge exits on any uncaught error by design (index.ts), and nothing
   * used to bring it back -- the EA then failed every reconnect (err 5272)
   * and the account sat offline until someone restarted it by hand.
   */
  private scheduleCrashRestart(code: number | null, signal: NodeJS.Signals | null): void {
    const decision = decideCrashRestart(this.crashRestarts, Date.now());
    this.crashRestarts = decision.history;
    if (!decision.restart) {
      logger.error("vps_bridge keeps crashing -- NOT restarting it again; check the log for the stack trace", {
        code,
        signal,
        restartsInWindow: decision.history.length,
      });
      return;
    }
    logger.warn("vps_bridge crashed -- restarting", {
      code,
      signal,
      delayMs: CRASH_RESTART_DELAY_MS,
      attempt: decision.history.length,
    });
    this.restartTimer = setTimeout(() => {
      this.restartTimer = undefined;
      if (this.wanted && !this.stopping) this.spawnBridge();
    }, CRASH_RESTART_DELAY_MS);
  }

  private stopBridge(): Promise<void> {
    if (this.restartTimer) {
      clearTimeout(this.restartTimer);
      this.restartTimer = undefined;
    }
    return new Promise((resolve) => {
      const child = this.child;
      if (!child) return resolve();
      this.stopping = true;
      child.once("exit", () => {
        this.stopping = false;
        resolve();
      });
      child.kill("SIGTERM");
      setTimeout(() => {
        if (this.child === child) child.kill("SIGKILL");
      }, KILL_GRACE_MS);
    });
  }

  private async pollControlFile(): Promise<void> {
    let raw: string;
    try {
      raw = fs.readFileSync(this.controlFilePath, "utf8");
    } catch {
      return; // no command file yet -- the normal steady state
    }
    const payload = parseControlFile(raw);
    if (!payload || payload.requestId === this.lastRequestId) return;
    this.lastRequestId = payload.requestId;
    logger.info("Acting on bridge control command", payload as unknown as Record<string, unknown>);
    if (payload.command === "STOP") {
      this.wanted = false;
      this.writeStatus("STOPPED", payload.command);
      await this.stopBridge();
    } else if (payload.command === "START") {
      this.wanted = true;
      this.crashRestarts = [];
      this.spawnBridge();
    } else if (payload.command === "RESTART") {
      this.wanted = true;
      this.crashRestarts = [];
      this.writeStatus("RESTARTING", payload.command);
      await this.stopBridge();
      this.spawnBridge();
    }
  }

  private writeStatus(state: BridgeState, lastCommand: string | null = null): void {
    try {
      fs.mkdirSync(path.dirname(this.statusFilePath), { recursive: true });
      fs.writeFileSync(this.statusFilePath, JSON.stringify({ state, lastCommand, asOf: Date.now() }));
    } catch (err) {
      logger.warn("Could not write bridge status file", { err: String(err) });
    }
  }

  private async shutdown(): Promise<void> {
    if (this.pollTimer) clearInterval(this.pollTimer);
    this.wanted = false;
    await this.stopBridge();
    process.exit(0);
  }
}

if (require.main === module) {
  new BridgeSupervisor().start();
}
