import { execFile, spawn, type SpawnOptions } from "node:child_process";
import * as fs from "node:fs";
import * as path from "node:path";
import { config } from "../config";
import { createLogger } from "../logger";
import { envString } from "../utils/envString";
import { decodeLogBuffer, diagnoseTerminalLogsDetailed, type DiagnosisKind } from "./terminalLogDiagnosis";
import {
  assessServerList,
  collectServerListSources,
  evidenceRank,
  INSTALL_MARKER,
  installServerList,
  isServerAddress,
  rankServerLists,
  readInstallMarker,
  SERVERS_DAT,
  type ServerListEvidence,
} from "./serverListDiscovery";
import { compareVersions, formatVersion, type FileVersion } from "./peVersion";
import { buildOf, copyProgramFiles, isSyncLeftover, newestBuild } from "./programFileSync";
import type {
  AddAccountPayload,
  ManagedTerminalPayload,
  ManagedTerminalStage,
  ManagedTerminalState,
  ManagedTerminalsPayload,
} from "../schemas/types";

const logger = createLogger("terminals");

/**
 * Terminal provisioning: adding an MT5 account from the app instead of over
 * RDP.
 *
 * One MT5 terminal process can be logged into exactly one account, and MQL5
 * has no call to switch it to another -- so "add an account" can only mean
 * "start another terminal". This does what mt5_ea/scripts/run-headless.ps1
 * does by hand: clone a portable template install into
 * TERMINALS_ROOT_DIR/<login>/, drop a `/config:` startup ini into it that
 * logs in and attaches BridgeEA with a preset, and launch it. The account
 * then shows up in the app the ordinary way -- its EA connects over TCP and
 * sends INIT -- which is also how this class learns the login worked.
 *
 * What it deliberately never does:
 *   - store the password. It goes into the startup ini and nowhere else, and
 *     that file is deleted as soon as the EA connects (or after
 *     iniDeleteAfterMs, whichever is first). The registry file holds login,
 *     server and preset only.
 *   - touch a terminal it did not start. Only processes whose executable is
 *     this class's own clone of the template are ever killed; a terminal
 *     somebody launched by hand is out of reach by construction.
 */

export class ProvisioningError extends Error {
  constructor(
    readonly code: string,
    message: string
  ) {
    super(message);
    this.name = "ProvisioningError";
  }
}

/** A launched terminal process. `pid` can be undefined when the spawn itself failed. */
export interface LaunchedTerminal {
  pid?: number;
  onExit(callback: (code: number | null) => void): void;
}

/**
 * The OS-facing half, injected so tests never spawn anything. The default
 * (windowsProcessOps) is Windows-only, like MT5 itself on a VPS.
 */
export interface TerminalProcessOps {
  launch(exePath: string, args: string[], cwd: string): LaunchedTerminal;
  /** PIDs of running processes whose executable is exactly `exePath`. */
  findPids(exePath: string): Promise<number[]>;
  kill(pid: number): void;
  /**
   * Whether this process has administrator rights, which the terminals it
   * starts inherit: MT5 then installs its updates without Windows asking for
   * permission. Undefined when it can't tell.
   */
  isElevated?(): Promise<boolean | undefined>;
}

export interface TerminalProvisionerOptions {
  templateDir?: string;
  rootDir: string;
  presetsDir: string;
  /** Folder holding the freshly compiled BridgeEA.ex5 (mt5_ea/); copied into each clone on every launch. */
  eaDir?: string;
  /** Pre-set Algo Trading + the 127.0.0.1 allow-list in each clone's config/common.ini (default on). */
  autoConfigureExperts?: boolean;
  registryPath: string;
  maxTerminals: number;
  /** TESTING ONLY, see TerminalRecord.password. Off unless the operator opts in. */
  storePasswordsInsecure?: boolean;
  loginTimeoutMs: number;
  iniDeleteAfterMs: number;
  platform: NodeJS.Platform;
  ops: TerminalProcessOps;
  /** Live EA connections (tcpBridge.listAccountIds), to spot a login that is already running somewhere. */
  connectedAccounts: () => string[];
  now?: () => number;
  /** TERMINAL_SERVER_SOURCES: more MT5 folders whose server list a new account may borrow (serverListDiscovery.ts). */
  serverListDirs?: string[];
  /** TERMINAL_SCAN_INSTALLED_TERMINALS: also look at MT5 installed on this machine (default on). */
  scanInstalledTerminals?: boolean;
  /** %APPDATA%, where a non-portable MT5 keeps its data. Injected so tests never read the real one. */
  appDataDir?: string;
  /** %ProgramFiles% (and %ProgramW6432%), searched for installs run with /portable. Injected likewise. */
  programFilesDirs?: string[];
  /**
   * TERMINAL_SYNC_PROGRAM_FILES: before a launch, bring the template and the
   * terminal up to the newest MT5 build on the VPS (programFileSync.ts), so
   * MT5 doesn't install a build there that the VPS already has (default on).
   */
  syncProgramFiles?: boolean;
}

/**
 * What a launch did about the clone's server list, so a terminal that then
 * never tries to log in can be told what was already tried (serverListHint).
 *   address    the server was given as host:port, which needs no list.
 *   kept       the clone's own list already shows it knows the server.
 *   copied     a first add borrowed a list from `from` (serverListDiscovery.ts).
 *   searched   a first add looked at `checked` lists and none showed it knows the server.
 *   unchanged  not a first add, and nothing shows its list knows the server.
 */
export interface ServerListOutcome {
  action: "address" | "kept" | "copied" | "searched" | "unchanged";
  from?: string;
  evidence?: ServerListEvidence;
  checked?: number;
}

/** What survives a bridge restart. Never the password. */
interface TerminalRecord {
  login: string;
  // TODO(security): TESTING ONLY. Present only when
  // TERMINAL_STORE_PASSWORDS_INSECURE is on, and then sits in PLAINTEXT in
  // the registry file. Must be replaced before production (encrypted store
  // such as Windows DPAPI, or force the trader to re-enter it) -- tracked in
  // next.md section 8.
  password?: string;
  server: string;
  preset: string;
  chartSymbol: string;
  chartPeriod: string;
  addedAt: number;
  /** STOP_TERMINAL: deliberately powered off. resumeAll and the EA-lost-link handler leave it alone. */
  standby?: boolean;
}

interface LiveState {
  state: ManagedTerminalState;
  lastError?: string;
  /** Only meaningful while state is "starting". */
  stage?: ManagedTerminalStage;
  progress?: number;
  loginTimer?: NodeJS.Timeout;
  /** Polls the terminal's Journal for a login failure that makes waiting out loginTimer pointless. */
  earlyTimer?: NodeJS.Timeout;
  iniTimer?: NodeJS.Timeout;
  /** Set while the launch is the account's first one (ADD_ACCOUNT): a timeout then removes it again. */
  adding: boolean;
  /**
   * The launch carried credentials (a first add, or a restart / power-on /
   * re-add with a password), so a login the Journal shows rejected is final
   * and is reported at once instead of after the full login timeout. A
   * plain restart resumes the login the terminal saved and keeps waiting.
   */
  failFast?: boolean;
  /** this.now() at launch, so a timeout only reports handshake events from its own wait. */
  launchedAt?: number;
  /** What this launch did about the server list; see ServerListOutcome. */
  serverList?: ServerListOutcome;
}

/**
 * EA handshake outcomes the TCP layer reports before it knows which login a
 * socket belongs to. A failed add reads back the ones from its own wait, so
 * "no EA connected" can say how far the EA got. `awaiting_login` is an EA
 * that sent INIT for account 0 because its terminal had not logged in yet
 * (tcpBridge leaves those unregistered).
 */
export type HandshakeEventKind =
  | "unmatched_init"
  | "init_timeout"
  | "closed_before_init"
  | "rejected_ip"
  | "awaiting_login";
interface HandshakeEvent {
  at: number;
  kind: HandshakeEventKind;
  accountId?: string;
}
const MAX_HANDSHAKE_EVENTS = 50;

export type TerminalStatusListener = (status: ManagedTerminalPayload) => void;

const TERMINAL_EXE = "terminal64.exe";
const EA_FILE = "BridgeEA.ex5";
const STARTUP_INI = "mtx-startup.ini";
/**
 * Journal files read to tell whether a clone has logged in to its server
 * before. More than for other folders (SOURCE_LOG_FILES): this answer decides
 * whether its list may be replaced at all, and a terminal left running for
 * weeks only logs a login when it reconnects.
 */
const OWN_LOG_FILES = 31;
const DEFAULT_CHART_SYMBOL = "EURUSD";
const DEFAULT_CHART_PERIOD = "M15";
/** How long a restart waits for the old process to go away before launching the new one. */
const KILL_WAIT_MS = 10_000;
/** Log stamps are the terminal's clock, rounded down to the second. */
const LOG_CLOCK_SLACK_MS = 2_000;
/** How often a starting terminal's Journal is checked for a login that has already failed. */
const EARLY_CHECK_MS = 5_000;
/**
 * A terminal that has loaded the EA but logged nothing about a login is only
 * called broken after this long: a healthy first login (server list fetch,
 * history sync) can take a while to print its first Network line.
 */
const NO_LOGIN_ATTEMPT_GRACE_MS = 45_000;
const KILL_POLL_MS = 500;
/**
 * Template folders (relative to the template root, lower-case, "/" separated)
 * left out of a clone. They are run-time data MT5 rebuilds on its own -- the
 * broker's price history is re-synced at login -- and the template terminal
 * keeps them locked while it is open, which is what made Windows refuse the
 * copy with EBUSY.
 */
const CLONE_EXCLUDED_DIRS = new Set(["bases", "logs", "tester", "mql5/logs"]);
/** Suffix of the folder a clone is built in; renamed into place only once complete. */
const PARTIAL_SUFFIX = ".partial";
/** Minimum gap between two clone-progress pushes to the app. */
const PROGRESS_EMIT_INTERVAL_MS = 250;

/** Every file under `root` that belongs in a clone, as paths relative to `root`. */
function collectCloneFiles(root: string, relative = ""): string[] {
  const files: string[] = [];
  for (const entry of fs.readdirSync(path.join(root, relative), { withFileTypes: true })) {
    const rel = relative ? `${relative}/${entry.name}` : entry.name;
    if (entry.isDirectory()) {
      if (CLONE_EXCLUDED_DIRS.has(rel.toLowerCase())) continue;
      files.push(...collectCloneFiles(root, rel));
    } else if (entry.isFile() && !isSyncLeftover(entry.name)) {
      files.push(rel);
    }
  }
  return files;
}

/**
 * The "Default" chart profile folders a /portable MT5 clone may load on
 * launch (config/common.ini's [Charts] ProfileLast, which every clone
 * inherits as "Default" from the template). There are two because MT5 in
 * portable mode resolves profile paths against the install dir itself,
 * and the template was built by copying both an installer-created
 * top-level `Profiles/` and the data folder's own `MQL5/Profiles/` --
 * whichever one a given MT5 build actually reads, clearing both is a
 * harmless no-op on the other.
 */
const CHART_PROFILE_DEFAULT_DIRS = [
  path.join("Profiles", "Charts", "Default"),
  path.join("MQL5", "Profiles", "Charts", "Default"),
];

/**
 * Deletes every `chartNN.chr` in a clone's Default chart profile so the
 * terminal opens ONLY the one chart the EA's own StartUp Symbol=/Period=
 * requests (renderStartupIni), instead of also restoring the template's
 * four-pair default layout (EURUSD/USDCHF/GBPUSD/USDJPY -- MetaQuotes'
 * stock profile every fresh install/clone ships with).
 *
 * Safe specifically because this bridge's startup ini always sets Symbol:
 * per MT5's own documented startup behaviour, setting [StartUp] Symbol
 * opens that chart independent of what the loaded profile already
 * contains -- an empty profile does not prevent the EA's own chart from
 * opening, it only removes the other four that have nothing to do with
 * this account. `order.wnd` (the floating order-entry panel's last
 * position, not a chart) is deliberately left alone.
 *
 * Called on EVERY launch (first add, restart, resume-on-boot), not just
 * the initial clone, so an existing clone that predates this behaviour is
 * self-healed the next time it starts rather than needing a re-add.
 * Best-effort: a clone mid-copy or a locked file must never block launch
 * over cosmetic chart clutter.
 */
export function pruneDefaultChartProfile(cloneDir: string): void {
  for (const rel of CHART_PROFILE_DEFAULT_DIRS) {
    const dir = path.join(cloneDir, rel);
    let entries: string[];
    try {
      entries = fs.readdirSync(dir);
    } catch {
      continue; // folder doesn't exist in this MT5 build's layout -- fine
    }
    for (const name of entries) {
      if (!/^chart\d+\.chr$/i.test(name)) continue;
      try {
        fs.unlinkSync(path.join(dir, name));
      } catch (err) {
        logger.warn("Could not remove a leftover default chart profile entry", {
          path: path.join(dir, name),
          error: (err as Error).message,
        });
      }
    }
  }
}

/**
 * Renders the `/config:` startup ini, the same keys run-headless.ps1 writes.
 * [Common] only when credentials are being supplied; without it the terminal
 * resumes whatever login it saved itself.
 *
 * The schema patterns keep CR/LF out of every value, but this re-checks:
 * a newline here would let a value write extra ini keys, and this function
 * must stay safe even if a future caller skips the schema.
 */
export function renderStartupIni(params: {
  login?: string;
  password?: string;
  server?: string;
  preset: string;
  chartSymbol: string;
  chartPeriod: string;
}): string {
  for (const value of Object.values(params)) {
    if (value !== undefined && /[\r\n]/.test(value)) {
      throw new ProvisioningError("INVALID_PAYLOAD", "Account details may not contain line breaks");
    }
  }
  const lines: string[] = [];
  if (params.login && params.password) {
    lines.push("[Common]", `Login=${params.login}`, `Password=${params.password}`);
    if (params.server) lines.push(`Server=${params.server}`);
  }
  lines.push(
    "[StartUp]",
    "Expert=BridgeEA",
    `ExpertParameters=${params.preset}.set`,
    `Symbol=${params.chartSymbol}`,
    `Period=${params.chartPeriod}`,
    "ShutdownTerminal=0"
  );
  return lines.join("\r\n") + "\r\n";
}

/** UTF-16LE with a BOM -- what run-headless.ps1's `Set-Content -Encoding Unicode` writes, and what MT5's ini reader expects. */
export function encodeIni(text: string): Buffer {
  return Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from(text, "utf16le")]);
}

/**
 * MT5 does not keep "Allow WebRequest for listed URL" as readable text: it
 * writes `WebRequestUrl=` as a hex blob (e.g. C426976C...) it encodes
 * itself, and a plain `127.0.0.1` -- or `<blob>;127.0.0.1` -- is not read
 * back. The bridge therefore never composes this value; it only carries one
 * MT5 wrote (from the template, set once through Tools > Options) forward.
 */
const WEBREQUEST_BLOB = /^[0-9a-f]{16,}$/i;

/** The raw value of [Experts] WebRequestUrl in a common.ini text, if any. */
export function webRequestUrlOf(ini: string | undefined): string | undefined {
  if (!ini) return undefined;
  let inExperts = false;
  for (const line of ini.split(/\r?\n/)) {
    const section = /^\s*\[([^\]]*)\]/.exec(line);
    if (section) {
      inExperts = section[1].trim().toLowerCase() === "experts";
      continue;
    }
    const m = inExperts ? /^\s*WebRequestUrl\s*=(.*)$/i.exec(line) : null;
    if (m) return m[1].trim();
  }
  return undefined;
}

/** True when this common.ini carries an allow-list MT5 itself wrote (see WEBREQUEST_BLOB). */
export function hasWebRequestAllowList(ini: string | undefined): boolean {
  return WEBREQUEST_BLOB.test(webRequestUrlOf(ini) ?? "");
}

/**
 * Decodes a common.ini as MT5 writes it (UTF-16LE with BOM), tolerating UTF-8
 * and UTF-16 without a BOM. Misreading UTF-16 as UTF-8 would have the merge
 * below rewrite the trader's settings as garbage, so the NUL-byte sniff in
 * decodeLogBuffer is used for the BOM-less case.
 */
export function decodeIni(buf: Buffer): string {
  return decodeLogBuffer(buf).replace(/^\uFEFF/, "");
}

/**
 * Sets the [Experts] keys the EA needs in a terminal's config/common.ini:
 * Algo Trading on, WebRequest on, and no "disable algo trading when the
 * account/profile changes" (the login at startup is an account change, which
 * would otherwise reload the EA with trading switched off). Every other
 * section/key is kept.
 *
 * The allow-list (MT5 gates the native Socket* calls by it) is a value MT5
 * encodes itself, so it is never composed here: an existing MT5-written value
 * is left untouched, and a missing or unreadable one is replaced by
 * `templateWebRequestUrl` when that is MT5-written. Pure; `existing` is
 * undefined when the file does not exist yet.
 */
export function mergeCommonIniExperts(existing: string | undefined, templateWebRequestUrl?: string): string {
  const wanted: Record<string, string> = {
    Enabled: "1",
    AllowLiveTrading: "1",
    WebRequest: "1",
    Account: "0",
    Profile: "0",
  };
  const lines = existing ? existing.split(/\r?\n/) : [];
  if (lines.length && lines[lines.length - 1] === "") lines.pop();

  let start = lines.findIndex((l) => l.trim().toLowerCase() === "[experts]");
  if (start < 0) {
    if (lines.length) lines.push("");
    lines.push("[Experts]");
    start = lines.length - 1;
  }
  let end = lines.findIndex((l, i) => i > start && /^\s*\[/.test(l));
  if (end < 0) end = lines.length;

  const setKey = (key: string, valueOf: (current: string | undefined) => string): void => {
    for (let i = start + 1; i < end; i++) {
      const m = /^\s*([^=;\s][^=]*?)\s*=(.*)$/.exec(lines[i]);
      if (m && m[1].toLowerCase() === key.toLowerCase()) {
        lines[i] = `${key}=${valueOf(m[2].trim())}`;
        return;
      }
    }
    lines.splice(end, 0, `${key}=${valueOf(undefined)}`);
    end++;
  };

  for (const [key, value] of Object.entries(wanted)) setKey(key, () => value);
  if (!WEBREQUEST_BLOB.test(webRequestUrlOf(existing) ?? "") && WEBREQUEST_BLOB.test(templateWebRequestUrl ?? "")) {
    setKey("WebRequestUrl", () => templateWebRequestUrl!.trim());
  }
  return lines.join("\r\n") + "\r\n";
}

/** The login part of an EA account_id ("12345678" or "12345678:XGrid", see BridgeEA.mq5's BuildAccountId). */
export function loginOfAccountId(accountId: string): string {
  return accountId.split(":")[0];
}

/**
 * The second half of a "never tried to log in" failure: what the launch
 * already did about the server list, and the way forward that is left.
 * A missing server is the usual cause (terminalLogDiagnosis.ts), and the
 * trader can't see the VPS, so this says where the bridge looked.
 */
export function serverListHint(server: string, outcome: ServerListOutcome | undefined): string {
  const byAddress = "add the account with the server's address instead of its name (host:port, which the broker can give you)";
  /** Why a list was taken to know the server, said of the list. */
  const why = (evidence: ServerListEvidence | undefined): string => {
    switch (evidence) {
      case "logged_in":
        return "a terminal using it has logged in to that server";
      case "listed":
        return "the server's name is in it";
      case "broker_name":
        return "it looks like the broker's own install";
      default:
        return "nothing showed it was wrong";
    }
  };
  switch (outcome?.action) {
    case "address":
      return `It was given the address ${server} directly: check the host and port with the broker.`;
    case "copied":
      return (
        `The bridge gave it the server list of ${outcome.from ?? "another MT5 on this VPS"} (${why(outcome.evidence)}), ` +
        `so check that "${server}" is spelled exactly as in MT5, or ${byAddress}.`
      );
    case "kept":
      return (
        `Its server list already seemed to have ${server} (${why(outcome.evidence)}), ` +
        `so check that the name is spelled exactly as in MT5, or ${byAddress}.`
      );
    case "searched": {
      const checked = outcome.checked ?? 0;
      const looked =
        checked > 1
          ? `None of the ${checked} MT5 server lists on this VPS (the template, other accounts' terminals, installed MT5s) is known to have ${server}.`
          : checked === 1
            ? `The one MT5 server list found on this VPS is not known to have ${server}.`
            : "No MT5 server list on this VPS is known to have it.";
      return (
        `${looked} Install the broker's own MetaTrader 5 on this VPS and open it once, or log in to ${server} once in ` +
        `any MetaTrader 5 there, then add the account again -- the bridge finds that list by itself -- or ${byAddress}.`
      );
    }
    default:
      return (
        `Delete the account and add it again: adding looks across this VPS for a server list that has ${server}. ` +
        `Or ${byAddress}.`
      );
  }
}

export class TerminalProvisioner {
  private readonly records = new Map<string, TerminalRecord>();
  private readonly live = new Map<string, LiveState>();
  private readonly handshakeEvents: HandshakeEvent[] = [];
  /** Logins with an add/restart in flight, so two taps can't launch two terminals into one folder. */
  private readonly busy = new Set<string>();
  private readonly listeners: TerminalStatusListener[] = [];
  private readonly now: () => number;
  /** Adds copying the template right now: its programs are not replaced meanwhile. */
  private cloning = 0;
  /** A copy of a newer MT5 build into the template in progress: adds wait for it before cloning. */
  private templateUpdate: Promise<void> | undefined;
  /** Whether this bridge, and so every terminal it starts, has administrator rights; undefined until checked. */
  private elevated: boolean | undefined;

  constructor(private readonly options: TerminalProvisionerOptions) {
    this.now = options.now ?? Date.now;
  }

  /** Whether this bridge can provision at all, and if not, why -- the app hides "Add account" when not. */
  availability(): { available: boolean; reason?: string } {
    if (this.options.platform !== "win32") {
      return { available: false, reason: "Adding accounts needs the bridge to run on Windows, next to MetaTrader 5." };
    }
    const template = this.options.templateDir;
    if (!template) {
      return { available: false, reason: "TERMINAL_TEMPLATE_DIR is not set in the bridge's .env." };
    }
    if (!fs.existsSync(path.join(template, TERMINAL_EXE))) {
      return { available: false, reason: `No ${TERMINAL_EXE} in TERMINAL_TEMPLATE_DIR (${template}).` };
    }
    if (!this.findEaSource()) {
      return {
        available: false,
        reason:
          `No ${EA_FILE} found in TERMINAL_EA_DIR or ${path.join(template, "MQL5", "Experts")}. ` +
          "Compile it first (mt5_ea/scripts/compile-ea.ps1).",
      };
    }
    return { available: true };
  }

  onStatus(listener: TerminalStatusListener): void {
    this.listeners.push(listener);
  }

  list(): ManagedTerminalsPayload {
    const { available, reason } = this.availability();
    return {
      available,
      reason,
      maxTerminals: this.options.maxTerminals,
      terminals: [...this.records.values()].map((record) => this.describe(record)),
    };
  }

  /** Reads the registry written by earlier runs. A missing file is an empty registry; a corrupt one is logged and treated the same. */
  load(): void {
    if (this.options.storePasswordsInsecure) {
      logger.warn(
        "TERMINAL_STORE_PASSWORDS_INSECURE is on: account passwords are kept in PLAINTEXT in the terminal registry. TESTING ONLY -- turn off before production."
      );
    }
    let raw: string;
    try {
      raw = fs.readFileSync(this.options.registryPath, "utf8");
    } catch {
      return;
    }
    try {
      const parsed = JSON.parse(raw) as { terminals?: unknown };
      for (const entry of Array.isArray(parsed.terminals) ? parsed.terminals : []) {
        const record = entry as Partial<TerminalRecord>;
        if (typeof record.login !== "string" || !/^[0-9]{1,20}$/.test(record.login)) continue;
        this.records.set(record.login, {
          login: record.login,
          server: String(record.server ?? ""),
          preset: String(record.preset ?? "Standard_Account"),
          chartSymbol: String(record.chartSymbol ?? DEFAULT_CHART_SYMBOL),
          chartPeriod: String(record.chartPeriod ?? DEFAULT_CHART_PERIOD),
          addedAt: typeof record.addedAt === "number" ? record.addedAt : this.now(),
          ...(record.standby === true ? { standby: true } : {}),
          // TODO(security): TESTING ONLY plaintext password, see TerminalRecord.password.
          // Ignored when the flag is off, so turning it off stops using (and,
          // at the next save, drops) any password left in the file.
          password:
            this.options.storePasswordsInsecure && typeof record.password === "string" ? record.password : undefined,
        });
      }
    } catch (err) {
      logger.error("Managed-terminal registry is unreadable; starting with none", {
        path: this.options.registryPath,
        error: (err as Error).message,
      });
    }
  }

  /**
   * Bridge startup: relaunch every registered terminal that isn't already
   * running. One already running (the bridge restarted, MT5 didn't) is left
   * alone -- its EA reconnects on its own and flips it to "running".
   */
  async resumeAll(): Promise<void> {
    if (!this.availability().available) return;
    // Alongside the relaunches, not before them: the answer is only needed for
    // the startup log and for login timeouts, which come much later.
    const permissions = this.checkUpdatePermissions();
    for (const record of this.records.values()) {
      // A terminal the trader powered off stays off across bridge restarts.
      if (record.standby) continue;
      try {
        const pids = await this.options.ops.findPids(this.exePathFor(record.login));
        if (pids.length > 0) {
          this.setState(record.login, this.isConnected(record.login) ? "running" : "not_connected");
          continue;
        }
        await this.launch(record, record.password, false);
      } catch (err) {
        this.setState(record.login, "not_connected", (err as Error).message);
      }
    }
    await permissions;
  }

  /**
   * Whether MT5 updates in the terminals this bridge starts will need someone
   * to answer Windows' administrator prompt on the VPS desktop. MT5's
   * LiveUpdate can't be switched off and, where UAC is on, asks for that
   * permission when it installs a build; a terminal started with
   * administrator rights (inherited from this process) is not asked. Logged
   * once at startup; also used in login-timeout messages.
   */
  async checkUpdatePermissions(): Promise<void> {
    if (this.options.platform !== "win32" || !this.options.ops.isElevated) return;
    try {
      this.elevated = await this.options.ops.isElevated();
    } catch {
      this.elevated = undefined;
    }
    if (this.elevated === true) {
      logger.info("Running with administrator rights: MetaTrader 5 installs updates in the terminals this bridge starts without a prompt");
    } else if (this.elevated === false) {
      logger.warn(
        "Running without administrator rights: when MetaTrader 5 installs an update in a terminal this bridge starts, Windows asks " +
          "for administrator permission on the VPS desktop and that terminal waits until someone answers. To avoid it, run " +
          "setup-windows.ps1 -RegisterStartupTask -RunElevated as administrator." +
          (this.options.syncProgramFiles !== false
            ? " Meanwhile the bridge copies the newest MT5 build it finds into each terminal before starting it, which avoids most of these installs."
            : "")
      );
    }
  }

  /**
   * ADD_ACCOUNT. Resolves once the terminal has been launched (state
   * "starting"); whether the login actually worked arrives later as a
   * TERMINAL_STATUS push. Throws ProvisioningError for anything refused up
   * front, which the caller reports to the app as an ERROR.
   *
   * Idempotent per login so two devices adding the same account both end up
   * with it: when the account is already managed, being set up, or already
   * connected, this resolves "attached" without launching, killing or
   * restarting anything and without using the request's password or preset.
   * The one refusal is a different broker server for a managed login -- the
   * same number on another server is almost certainly a typo, and silently
   * attaching would show the trader the wrong account.
   */
  async addAccount(request: AddAccountPayload): Promise<"started" | "attached"> {
    this.assertAvailable();
    const login = request.login;
    const existing = this.records.get(login);
    if (existing) return this.addExisting(existing, request);
    // First add still cloning/launching: its own TERMINAL_STATUS stream
    // reaches every unrestricted device, so this one just follows it.
    if (this.busy.has(login)) return "attached";
    // An EA this bridge didn't start; nothing to describe, and the account
    // already reaches the app through ordinary telemetry.
    if (this.isConnected(login)) return "attached";
    if (this.records.size + this.addsInFlight() >= this.options.maxTerminals) {
      const poweredOff = [...this.records.values()].filter((r) => r.standby).length;
      throw new ProvisioningError(
        "TERMINAL_LIMIT_REACHED",
        `This bridge already manages ${this.options.maxTerminals} accounts (MAX_MANAGED_TERMINALS)` +
          (poweredOff > 0 ? `, ${poweredOff} of them powered off` : "") +
          ". Delete one in the app, or raise MAX_MANAGED_TERMINALS in the bridge's .env."
      );
    }

    const record: TerminalRecord = {
      login,
      server: request.server,
      preset: request.preset,
      chartSymbol: request.chartSymbol ?? DEFAULT_CHART_SYMBOL,
      chartPeriod: request.chartPeriod ?? DEFAULT_CHART_PERIOD,
      addedAt: this.now(),
      // TODO(security): TESTING ONLY plaintext password at rest, see TerminalRecord.password.
      password: this.options.storePasswordsInsecure ? request.password : undefined,
    };

    this.busy.add(login);
    try {
      this.reportStage(record, "cloning", 0, true);
      await this.ensureClone(login, (percent) => this.reportStage(record, "cloning", percent, true));
      // A leftover process from an earlier failed attempt would hold the
      // folder; launching a second copy into it is undefined behaviour.
      await this.killManaged(login);
      // Registered before launch, so a bridge crash mid-add still knows this
      // terminal is its own and can stop or resume it.
      this.records.set(login, record);
      this.saveRegistry();
      await this.launch(record, request.password, true);
      logger.info("Managed terminal launched for new account", { login, server: record.server, preset: record.preset });
      return "started";
    } catch (err) {
      const failure =
        err instanceof ProvisioningError ? err : new ProvisioningError("PROVISIONING_FAILED", (err as Error).message);
      // Nothing was launched, so there is nothing to track: forget it again.
      this.live.delete(login);
      if (this.records.get(login) === record) {
        this.records.delete(login);
        this.saveRegistry();
      }
      // The app has been showing this add's progress; close the row out as
      // failed instead of leaving it on its last step.
      this.emitPayload({ ...this.describe(record), state: "failed", lastError: failure.message });
      throw failure;
    } finally {
      this.busy.delete(login);
    }
  }

  /**
   * ADD_ACCOUNT for a login this bridge already manages. Still idempotent
   * for what it was made idempotent for -- two devices adding the same
   * account: while the terminal is running, starting or being changed, this
   * attaches without touching it.
   *
   * A managed terminal that is down (powered off, crashed, not relaunched
   * after a VPS reboot) used to be "attached" too, which answered "starting"
   * and then did nothing. Adding it again now starts it with the password
   * and settings just entered: that is what the trader is asking for, and
   * with no MT5 process up there is nothing a launch could interrupt.
   *
   * Process up but no EA connected is refused with the way out instead: an
   * EA can be cut off from the bridge yet still run in MT5 and guard
   * positions (virtual SL/TP, kill-switch), and closing it is what the
   * app's confirmed Restart action is for.
   */
  private async addExisting(existing: TerminalRecord, request: AddAccountPayload): Promise<"started" | "attached"> {
    const login = existing.login;
    if (existing.server !== request.server) {
      throw new ProvisioningError(
        "ACCOUNT_ALREADY_MANAGED",
        `Account ${login} is already set up on this bridge on server ${existing.server}, not ${request.server}.`
      );
    }
    const state = this.live.get(login)?.state;
    if (this.busy.has(login) || this.isConnected(login) || state === "starting" || state === "running") {
      this.emitPayload(this.describe(existing));
      return "attached";
    }
    this.claim(login);
    const updated: TerminalRecord = {
      ...existing,
      preset: request.preset,
      chartSymbol: request.chartSymbol ?? existing.chartSymbol,
      chartPeriod: request.chartPeriod ?? existing.chartPeriod,
      // TODO(security): TESTING ONLY plaintext password at rest, see TerminalRecord.password.
      password: this.options.storePasswordsInsecure ? request.password : existing.password,
      standby: undefined,
    };
    try {
      if ((await this.options.ops.findPids(this.exePathFor(login))).length > 0) {
        // The EA may have reconnected while the process list was being read.
        if (this.isConnected(login)) {
          this.emitPayload(this.describe(existing));
          return "attached";
        }
        throw new ProvisioningError(
          "ACCOUNT_ALREADY_MANAGED",
          `Account ${login} is already on this bridge and its MetaTrader 5 is open, but its EA is not connected. ` +
            "Use Restart with password on the account to log it in again."
        );
      }
      this.records.set(login, updated);
      this.saveRegistry();
      await this.launch(updated, request.password, false);
      logger.info("Managed terminal started again by ADD_ACCOUNT", { login, wasStandby: existing.standby === true });
      return "started";
    } catch (err) {
      // Nothing was started: put the record back as it was (a powered-off
      // terminal stays powered off), so a retry starts from the same place.
      if (this.records.get(login) === updated) {
        this.records.set(login, existing);
        try {
          this.saveRegistry();
        } catch (saveErr) {
          logger.error("Could not update the managed-terminal registry", { error: (saveErr as Error).message });
        }
        this.emit(login);
      }
      throw err instanceof ProvisioningError ? err : new ProvisioningError("PROVISIONING_FAILED", (err as Error).message);
    } finally {
      this.busy.delete(login);
    }
  }

  /** RESTART_TERMINAL: stop the managed terminal if it's up, then launch it again. */
  async restart(login: string, password?: string): Promise<void> {
    this.assertAvailable();
    const record = this.records.get(login);
    if (!record) {
      throw new ProvisioningError(
        "TERMINAL_NOT_MANAGED",
        `Account ${login} wasn't added from the app, so this bridge won't restart its terminal.`
      );
    }
    if (this.busy.has(login)) {
      throw new ProvisioningError("TERMINAL_BUSY", `Account ${login} is already being restarted.`);
    }
    this.busy.add(login);
    try {
      await this.killManaged(login);
      // TODO(security): TESTING ONLY. A password the trader re-supplies here
      // replaces the stored one; with none supplied, the stored one (if the
      // testing flag saved it) is used so a plain restart can still log in.
      if (password !== undefined && this.options.storePasswordsInsecure) {
        record.password = password;
        this.saveRegistry();
      }
      await this.launch(record, password ?? record.password, false);
      logger.info("Managed terminal restarted", { login, withCredentials: password !== undefined });
    } catch (err) {
      throw err instanceof ProvisioningError ? err : new ProvisioningError("PROVISIONING_FAILED", (err as Error).message);
    } finally {
      this.busy.delete(login);
    }
  }

  /**
   * STOP_TERMINAL: power the managed terminal off and keep it off. The
   * `standby` flag is persisted before the kill so a bridge restart in the
   * middle cannot relaunch it, and so the EA's resulting disconnect is read
   * as intentional (no "lost connection" error, no critical notification).
   * Open positions stay with the broker; only this terminal's EA stops.
   */
  async standby(login: string): Promise<void> {
    this.assertAvailable();
    const record = this.requireManaged(login);
    this.claim(login);
    try {
      record.standby = true;
      this.saveRegistry();
      this.clearLiveTimers(login);
      await this.killManaged(login);
      this.live.set(login, { state: "stopped", adding: false });
      this.emit(login);
      logger.info("Managed terminal put on standby", { login });
    } catch (err) {
      throw err instanceof ProvisioningError ? err : new ProvisioningError("PROVISIONING_FAILED", (err as Error).message);
    } finally {
      this.busy.delete(login);
    }
  }

  /** START_TERMINAL: power a standby terminal back on; its EA re-sends its full state on connect. */
  async wake(login: string, password?: string): Promise<void> {
    this.assertAvailable();
    const record = this.requireManaged(login);
    this.claim(login);
    try {
      if (password !== undefined && this.options.storePasswordsInsecure) record.password = password;
      record.standby = undefined;
      this.saveRegistry();
      await this.killManaged(login);
      await this.launch(record, password ?? record.password, false);
      logger.info("Managed terminal woken from standby", { login });
    } catch (err) {
      // A failed launch must not leave it flagged as running; keep it parked so the app can retry.
      record.standby = true;
      this.saveRegistry();
      throw err instanceof ProvisioningError ? err : new ProvisioningError("PROVISIONING_FAILED", (err as Error).message);
    } finally {
      this.busy.delete(login);
    }
  }

  /**
   * DELETE_TERMINAL: kill the terminal and forget the account. The clone's
   * folder is left on disk (history, logs) -- only the registry entry goes,
   * so ADD_ACCOUNT can re-attach it later. The final status push carries
   * `removed: true` so apps drop the entry.
   */
  async remove(login: string): Promise<void> {
    this.assertAvailable();
    const record = this.requireManaged(login);
    this.claim(login);
    try {
      record.standby = true;
      this.clearLiveTimers(login);
      await this.killManaged(login);
      const payload = { ...this.describe(record), state: "stopped" as const, removed: true };
      this.records.delete(login);
      this.live.delete(login);
      this.saveRegistry();
      this.emitPayload(payload);
      logger.info("Managed terminal removed", { login });
    } catch (err) {
      throw err instanceof ProvisioningError ? err : new ProvisioningError("PROVISIONING_FAILED", (err as Error).message);
    } finally {
      this.busy.delete(login);
    }
  }

  isStandby(accountId: string): boolean {
    return this.records.get(loginOfAccountId(accountId))?.standby === true;
  }

  /**
   * True when this terminal's EA dropping off is the bridge's own doing:
   * powered off (standby), or being restarted / stopped / removed right now.
   * relay.ts skips the "terminal disconnected" page for these -- a Restart
   * the trader confirmed in the app is not an incident.
   */
  isDisconnectExpected(accountId: string): boolean {
    const login = loginOfAccountId(accountId);
    return this.isStandby(accountId) || (this.records.has(login) && this.busy.has(login));
  }

  private requireManaged(login: string): TerminalRecord {
    const record = this.records.get(login);
    if (!record) {
      throw new ProvisioningError(
        "TERMINAL_NOT_MANAGED",
        `Account ${login} wasn't added from the app, so this bridge won't manage its terminal.`
      );
    }
    return record;
  }

  private claim(login: string): void {
    if (this.busy.has(login)) {
      throw new ProvisioningError("TERMINAL_BUSY", `Account ${login} is already being changed.`);
    }
    this.busy.add(login);
  }

  private clearLiveTimers(login: string): void {
    const live = this.live.get(login);
    if (!live) return;
    if (live.loginTimer) clearTimeout(live.loginTimer);
    if (live.earlyTimer) clearInterval(live.earlyTimer);
    live.loginTimer = undefined;
    live.earlyTimer = undefined;
  }

  /** tcpBridge INIT for `accountId`: a managed terminal's EA is up, so its login worked. */
  handleEaConnected(accountId: string): void {
    const login = loginOfAccountId(accountId);
    if (!this.records.has(login)) {
      this.recordHandshake("unmatched_init", accountId);
      return;
    }
    const live = this.live.get(login);
    if (live?.loginTimer) clearTimeout(live.loginTimer);
    if (live?.earlyTimer) clearInterval(live.earlyTimer);
    if (live) {
      live.earlyTimer = undefined;
      live.loginTimer = undefined;
      live.adding = false;
    }
    // The EA only runs once the terminal has read the ini, so the plaintext
    // password can go now rather than waiting out iniDeleteAfterMs.
    this.deleteIni(login);
    this.setState(login, "running");
  }

  handleEaDisconnected(accountId: string): void {
    const login = loginOfAccountId(accountId);
    if (!this.records.has(login) || this.isConnected(login)) return;
    if (this.records.get(login)?.standby) return;
    // Being restarted/stopped by this bridge: that flow reports its own state
    // next, so no "lost its connection" error flashes up in between.
    if (this.busy.has(login)) return;
    if (this.live.get(login)?.state !== "running") return;
    this.setState(login, "not_connected", "The EA lost its connection to the bridge.");
  }

  /** tcpBridge: an EA socket was dropped before (or instead of) a valid INIT. */
  handleHandshakeDropped(kind: Exclude<HandshakeEventKind, "unmatched_init">): void {
    this.recordHandshake(kind);
  }

  private recordHandshake(kind: HandshakeEventKind, accountId?: string): void {
    this.handshakeEvents.push({ at: this.now(), kind, accountId });
    if (this.handshakeEvents.length > MAX_HANDSHAKE_EVENTS) this.handshakeEvents.shift();
  }

  /**
   * What the bridge itself saw of EA handshakes since `since`. Unmatched
   * INITs can be another, unmanaged terminal reconnecting, so they are
   * listed rather than blamed -- except account 0, which is always an EA
   * that connected before its terminal had logged in.
   */
  private describeHandshakes(login: string, since: number): string {
    const recent = this.handshakeEvents.filter((e) => e.at >= since);
    const count = (kind: HandshakeEventKind) => recent.filter((e) => e.kind === kind).length;
    const ids = [...new Set(recent.filter((e) => e.kind === "unmatched_init").map((e) => e.accountId ?? ""))];
    const parts: string[] = [];
    if (count("awaiting_login") > 0 || ids.some((id) => loginOfAccountId(id) === "0")) {
      parts.push(
        `An EA connected as account 0, i.e. before the terminal had logged in to ${login}, and the login never completed.`
      );
    }
    const others = ids.filter((id) => loginOfAccountId(id) !== "0");
    if (others.length > 0) {
      parts.push(`EAs that registered meanwhile: ${others.join(", ")} (none as ${login}).`);
    }
    const noInit = count("init_timeout") + count("closed_before_init");
    if (noInit > 0) parts.push(`${noInit} EA socket(s) reached the bridge but never sent INIT.`);
    if (count("rejected_ip") > 0) {
      parts.push("The bridge rejected an EA connection from an address not in TCP_ALLOWED_IPS.");
    }
    if (parts.length === 0) parts.push("No EA socket reached the bridge during the wait.");
    return parts.join(" ");
  }

  stop(): void {
    for (const live of this.live.values()) {
      if (live.loginTimer) clearTimeout(live.loginTimer);
      if (live.earlyTimer) clearInterval(live.earlyTimer);
      if (live.iniTimer) clearTimeout(live.iniTimer);
    }
  }

  private assertAvailable(): void {
    const { available, reason } = this.availability();
    if (!available) throw new ProvisioningError("PROVISIONING_UNAVAILABLE", reason ?? "Provisioning is unavailable.");
  }

  /**
   * Gives the clone a server list that knows record.server before launch, so
   * an add no longer needs the broker added to the template by hand. Best
   * effort throughout: a failure only means the terminal keeps the list it had.
   *
   *  - host:port needs no list.
   *  - A list the clone has logged in with, that names the server, or that an
   *    earlier add installed for this server is kept: nothing replaces a list
   *    that shows it knows the server with one that only may.
   *  - A first add (ADD_ACCOUNT, `adding`) whose list shows none of that
   *    borrows the surest list on this VPS: the template, other accounts'
   *    terminals, installed MT5s (serverListDiscovery.ts). Only first adds:
   *    every other launch is of a terminal that has logged in before, and a
   *    list that worked must not be swapped for a guess.
   *  - Otherwise a newer template list is copied over, as before.
   */
  private async prepareServerList(record: TerminalRecord, adding: boolean): Promise<ServerListOutcome> {
    const { login, server } = record;
    if (isServerAddress(server)) return { action: "address" };
    if (!adding) {
      const kept = await this.refreshServerList(login, server);
      return kept ? { action: "kept", evidence: kept } : { action: "unchanged" };
    }
    const target = path.join(this.dirFor(login), "config", SERVERS_DAT);
    try {
      const own = await this.ownServerList(login, server);
      if (own.proven) return { action: "kept", evidence: "logged_in" };
      const sources = await collectServerListSources({
        templateDir: this.options.templateDir,
        rootDir: this.options.rootDir,
        excludeLogin: login,
        serverOfLogin: (other) => this.records.get(other)?.server,
        server,
        extraDirs: this.options.serverListDirs,
        scanInstalled: this.options.scanInstalledTerminals,
        appDataDir: this.options.appDataDir,
        programFilesDirs: this.options.programFilesDirs,
      });
      const { candidates, checked } = await rankServerLists(sources, server);
      // Only a surer list replaces the clone's own: a retry after a failed
      // add searches again (the trader may since have logged in to the
      // server somewhere on the VPS) but never trades down.
      for (const candidate of candidates.filter((c) => evidenceRank(c.evidence) > evidenceRank(own.evidence))) {
        try {
          await installServerList(candidate.file, target, { server, evidence: candidate.evidence, source: candidate.source.label });
          logger.info("Gave the new terminal a server list that knows its server", {
            login,
            server,
            from: candidate.source.label,
            evidence: candidate.evidence,
          });
          return { action: "copied", from: candidate.source.label, evidence: candidate.evidence, checked };
        } catch (err) {
          // Locked by its running terminal, say: try the next one.
          logger.warn("Could not copy a server list into the new terminal", {
            login,
            from: candidate.source.label,
            error: (err as Error).message,
          });
        }
      }
      if (own.evidence) {
        await this.refreshServerList(login, server, own.evidence);
        return { action: "kept", evidence: own.evidence, checked };
      }
      logger.info("No server list on this VPS is known to have the new account's server", { login, server, checked });
      await this.refreshServerList(login, server, null);
      return { action: "searched", checked };
    } catch (err) {
      logger.warn("Could not look for a server list for the new terminal", { login, error: (err as Error).message });
    }
    const kept = await this.refreshServerList(login, server);
    return kept ? { action: "kept", evidence: kept } : { action: "unchanged" };
  }

  /**
   * How sure it is that the clone's own list knows `server`. `proven` when
   * the clone's own Journal shows a login to it; otherwise the surer of the
   * list's bytes and what an earlier add recorded when it installed the
   * list (INSTALL_MARKER).
   */
  private async ownServerList(login: string, server: string): Promise<{ evidence?: ServerListEvidence; proven: boolean }> {
    const dir = this.dirFor(login);
    const own = await assessServerList({ dir, label: "this account's terminal", kind: "account" }, server, OWN_LOG_FILES);
    if (!own) return { proven: false };
    if (own.evidence === "logged_in") return { evidence: "logged_in", proven: true };
    const installed = await readInstallMarker(path.join(dir, "config"), server);
    return { evidence: evidenceRank(installed) > evidenceRank(own.evidence) ? installed : own.evidence, proven: false };
  }

  /**
   * The clone is copied from the template once and reused by every later
   * launch, so a server the trader adds to the template afterwards (File >
   * Open an Account) would never reach it. Copy the template's server list
   * over when it is newer -- unless the clone's own list shows it knows the
   * server and the template's does not show that as surely. An older
   * template list is left alone, so a server added inside the clone itself
   * survives. `own` is the clone's evidence when the caller already has it
   * (null: none); otherwise it is read only if the template is newer, so a
   * plain restart costs no log reading. Returns that evidence when it is
   * why the template list was not copied. Best effort: a failure only means
   * the terminal keeps the list it had.
   */
  private async refreshServerList(
    login: string,
    server: string,
    own?: ServerListEvidence | null
  ): Promise<ServerListEvidence | undefined> {
    if (!this.options.templateDir) return undefined;
    const source = path.join(this.options.templateDir, "config", SERVERS_DAT);
    const target = path.join(this.dirFor(login), "config", SERVERS_DAT);
    try {
      if (!fs.existsSync(source)) return undefined;
      if (fs.existsSync(target) && fs.statSync(target).mtimeMs >= fs.statSync(source).mtimeMs) return undefined;
      const ownEvidence = own === undefined ? (await this.ownServerList(login, server)).evidence : (own ?? undefined);
      if (ownEvidence) {
        const template = await assessServerList({ dir: this.options.templateDir, label: "the template", kind: "template" }, server);
        if (evidenceRank(template?.evidence) < evidenceRank(ownEvidence)) {
          logger.info("Kept the terminal's server list: the newer template list is not known to have its server", {
            login,
            server,
          });
          return ownEvidence;
        }
      }
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.copyFileSync(source, target);
      // copyFileSync stamps "now"; carry the template's time so the next
      // launch compares like with like.
      const { atime, mtime } = fs.statSync(source);
      fs.utimesSync(target, atime, mtime);
      // The list is the template's now, not one an add chose for this server.
      fs.rmSync(path.join(path.dirname(target), INSTALL_MARKER), { force: true });
      logger.info("Refreshed the terminal's server list from the template", { login });
    } catch (err) {
      logger.warn("Could not refresh the terminal's server list", { login, error: (err as Error).message });
    }
    return undefined;
  }

  /**
   * Brings the template and this login's terminal up to the newest MT5 build
   * on the VPS before the terminal starts (programFileSync.ts), so MT5 has no
   * update to install in it -- and no administrator prompt to wait on.
   *
   * The newest build is the template's, or one an account's terminal
   * installed itself. The template is only written while it isn't open and no
   * add is copying it; the terminal only before its own launch. Best effort:
   * a failure only means MT5 installs the update itself, as before.
   */
  private async syncProgramFiles(login: string): Promise<void> {
    const template = this.options.templateDir;
    if (this.options.syncProgramFiles === false || !template) return;
    try {
      const templateBuild = await buildOf(template);
      if (!templateBuild) return;
      let accounts: string[] = [];
      try {
        accounts = (await fs.promises.readdir(this.options.rootDir, { withFileTypes: true }))
          .filter((e) => e.isDirectory() && /^[0-9]{1,20}$/.test(e.name))
          .map((e) => this.dirFor(e.name));
      } catch {
        // No terminals folder yet: only the template counts.
      }
      const installed = await newestBuild(accounts);
      let newest = { dir: template, version: templateBuild };
      if (installed && compareVersions(installed.version, templateBuild) > 0) {
        newest = installed;
        await this.updateTemplate(installed, templateBuild);
      }

      const dir = this.dirFor(login);
      const own = await buildOf(dir);
      if (own && newest.dir !== dir && compareVersions(newest.version, own) > 0) {
        await copyProgramFiles(newest.dir, dir, newest.version);
        logger.info("Brought the terminal up to the newest MetaTrader 5 build on this VPS before starting it", {
          login,
          build: formatVersion(newest.version),
          was: formatVersion(own),
          from: newest.dir === template ? "template" : newest.dir,
        });
      }
    } catch (err) {
      logger.warn("Could not bring MetaTrader 5 up to the newest build; it installs the update itself", {
        login,
        error: (err as Error).message,
      });
    }
  }

  /** The template's half of syncProgramFiles: copy in a newer build an account's terminal installed. */
  private async updateTemplate(newest: { dir: string; version: FileVersion }, current: FileVersion): Promise<void> {
    const template = this.options.templateDir!;
    if (this.cloning > 0 || this.templateUpdate) {
      logger.info("An add is copying the template; it gets the newer MetaTrader 5 build at a later launch");
      return;
    }
    // Claimed before the first await, so an add can't start cloning in between.
    let release: () => void = () => undefined;
    this.templateUpdate = new Promise<void>((resolve) => {
      release = resolve;
    });
    try {
      if ((await this.options.ops.findPids(path.join(template, TERMINAL_EXE))).length > 0) {
        logger.info("The template's MetaTrader 5 is open; it gets the newer build at a later launch", {
          build: formatVersion(newest.version),
        });
        return;
      }
      await copyProgramFiles(newest.dir, template, newest.version);
      logger.info("Brought the template up to the MetaTrader 5 build an account's terminal installed", {
        from: newest.dir,
        build: formatVersion(newest.version),
        was: formatVersion(current),
      });
    } catch (err) {
      // The account's terminal can still take the build straight from newest.dir.
      logger.warn("Could not copy the newer MetaTrader 5 build into the template", { error: (err as Error).message });
    } finally {
      this.templateUpdate = undefined;
      release();
    }
  }

  /** The compiled EA to install: the freshly built one if present, else whatever the template already carries. */
  private findEaSource(): string | undefined {
    const candidates = [
      this.options.eaDir ? path.join(this.options.eaDir, EA_FILE) : undefined,
      this.options.templateDir ? path.join(this.options.templateDir, "MQL5", "Experts", EA_FILE) : undefined,
    ];
    return candidates.find((c): c is string => !!c && fs.existsSync(c));
  }

  private async launch(record: TerminalRecord, password: string | undefined, adding: boolean): Promise<void> {
    const dir = this.dirFor(record.login);
    // A detached spawn of a missing file fails only asynchronously, which
    // would leave this waiting out the whole login timeout and then blame the
    // password. (A first add has just cloned it; this catches a clone whose
    // terminal64.exe was removed afterwards, e.g. by an antivirus.)
    if (!fs.existsSync(this.exePathFor(record.login))) {
      throw new ProvisioningError(
        "PROVISIONING_FAILED",
        `MetaTrader 5 is missing from ${dir} (no ${TERMINAL_EXE}). Delete the account in the app and add it again.`
      );
    }
    const presetFile = path.join(this.options.presetsDir, `${record.preset}.set`);
    if (!fs.existsSync(presetFile)) {
      throw new ProvisioningError("PROVISIONING_FAILED", `Preset ${record.preset}.set not found in ${this.options.presetsDir}.`);
    }
    const eaSource = this.findEaSource();
    if (!eaSource) {
      throw new ProvisioningError("PROVISIONING_FAILED", `${EA_FILE} not found; compile the EA (mt5_ea/scripts/compile-ea.ps1).`);
    }
    this.reportStage(record, "configuring", undefined, adding);
    await this.syncProgramFiles(record.login);
    const expertsTarget = path.join(dir, "MQL5", "Experts");
    fs.mkdirSync(expertsTarget, { recursive: true });
    fs.copyFileSync(eaSource, path.join(expertsTarget, EA_FILE));

    const presetsTarget = path.join(dir, "MQL5", "Presets");
    fs.mkdirSync(presetsTarget, { recursive: true });
    fs.copyFileSync(presetFile, path.join(presetsTarget, `${record.preset}.set`));

    const serverList = await this.prepareServerList(record, adding);

    // Only the EA's own chart (its StartUp Symbol=/Period=, set just below)
    // should end up open -- not the template's four-pair default profile.
    // See pruneDefaultChartProfile's doc comment for why this is safe.
    pruneDefaultChartProfile(dir);

    if (this.options.autoConfigureExperts !== false) {
      // Before launch: MT5 rewrites common.ini on exit, so this must not race a running terminal.
      const commonIni = path.join(dir, "config", "common.ini");
      const existing = fs.existsSync(commonIni) ? decodeIni(fs.readFileSync(commonIni)) : undefined;
      const templateIni = path.join(this.options.templateDir ?? "", "config", "common.ini");
      let templateUrl: string | undefined;
      try {
        if (this.options.templateDir && fs.existsSync(templateIni)) {
          templateUrl = webRequestUrlOf(decodeIni(fs.readFileSync(templateIni)));
        }
      } catch {
        // Unreadable template ini: carry on with what the clone has.
      }
      const merged = mergeCommonIniExperts(existing, templateUrl);
      fs.mkdirSync(path.dirname(commonIni), { recursive: true });
      fs.writeFileSync(commonIni, encodeIni(merged));
      if (!hasWebRequestAllowList(merged)) {
        logger.warn(
          "No allow-list for 127.0.0.1 in this terminal: the EA's socket will be refused (error 4014). In the template " +
            "terminal tick Tools > Options > Expert Advisors > Allow WebRequest for listed URL, add 127.0.0.1, and re-add.",
          { login: record.login }
        );
      }
    }

    const iniPath = path.join(dir, STARTUP_INI);
    const ini = renderStartupIni({
      login: record.login,
      password,
      server: record.server,
      preset: record.preset,
      chartSymbol: record.chartSymbol,
      chartPeriod: record.chartPeriod,
    });
    fs.writeFileSync(iniPath, encodeIni(ini), { mode: 0o600 });

    const previous = this.live.get(record.login);
    if (previous?.loginTimer) clearTimeout(previous.loginTimer);
    if (previous?.earlyTimer) clearInterval(previous.earlyTimer);
    if (previous?.iniTimer) clearTimeout(previous.iniTimer);
    const live: LiveState = {
      state: "starting",
      adding,
      failFast: adding || password !== undefined,
      stage: "launching",
      serverList,
    };
    this.live.set(record.login, live);
    this.emitPayload(this.describe(record));

    let child: LaunchedTerminal;
    try {
      child = this.options.ops.launch(this.exePathFor(record.login), ["/portable", `/config:"${iniPath}"`], dir);
    } catch (err) {
      this.deleteIni(record.login);
      live.state = "not_connected";
      live.lastError = `Could not start MetaTrader 5: ${(err as Error).message}`;
      throw new ProvisioningError("PROVISIONING_FAILED", `Could not start MetaTrader 5: ${(err as Error).message}`);
    }

    live.stage = "logging_in";
    live.launchedAt = this.now();
    live.iniTimer = setTimeout(() => this.deleteIni(record.login), this.options.iniDeleteAfterMs);
    live.loginTimer = setTimeout(() => void this.handleLoginTimeout(record.login), this.options.loginTimeoutMs);
    live.earlyTimer = setInterval(() => void this.checkEarlyFailure(record.login), EARLY_CHECK_MS);

    child.onExit((code) => {
      // Not a verdict on its own: MT5's live updater exits and relaunches
      // the terminal, and a still-"starting" login gets its answer from the
      // timeout above either way. Only a terminal that was otherwise idle
      // is reported as stopped.
      logger.info("Managed terminal process exited", { login: record.login, code });
      const current = this.live.get(record.login);
      if (current === live && current.state === "not_connected" && !this.isConnected(record.login)) {
        this.setState(record.login, "stopped", "The MetaTrader 5 process exited.");
      }
    });

    this.emit(record.login);
  }

  /**
   * Fails a still-starting terminal as soon as its Journal says the login
   * cannot succeed, instead of idling until the full login timeout. Only
   * definitive evidence counts; anything ambiguous keeps waiting.
   */
  private async checkEarlyFailure(login: string): Promise<void> {
    const live = this.live.get(login);
    if (!live || live.state !== "starting") {
      if (live?.earlyTimer) clearInterval(live.earlyTimer);
      return;
    }
    let found: ReturnType<typeof diagnoseTerminalLogsDetailed>;
    try {
      found = diagnoseTerminalLogsDetailed(this.dirFor(login), (live.launchedAt ?? 0) - LOG_CLOCK_SLACK_MS);
    } catch {
      return;
    }
    const elapsed = this.now() - (live.launchedAt ?? this.now());
    // Only a launch that carried credentials is failed early: a plain restart
    // resumes a saved login and is judged by the full timeout, as before.
    if (!live.failFast || !found) return;
    const definitive =
      found.kind === "login_rejected" || (found.kind === "no_login_attempt" && elapsed >= NO_LOGIN_ATTEMPT_GRACE_MS);
    if (!definitive) return;
    // Re-check: the EA may have connected while the logs were being read.
    if (this.live.get(login) !== live || live.state !== "starting") return;
    const seconds = Math.round(elapsed / 1000);
    await this.failStart(login, live, `No EA connected for ${login} after ${seconds}s. ${this.explain(login, live, found)}`);
  }

  /** A log diagnosis, plus what was done about the server list when the terminal never tried to log in. */
  private explain(login: string, live: LiveState, found: { message: string; kind: DiagnosisKind }): string {
    if (found.kind !== "no_login_attempt") return found.message;
    const server = this.records.get(login)?.server;
    return server ? `${found.message} ${serverListHint(server, live.serverList)}` : found.message;
  }

  private async handleLoginTimeout(login: string): Promise<void> {
    const live = this.live.get(login);
    if (!live || live.state !== "starting") return;
    const seconds = Math.round(this.options.loginTimeoutMs / 1000);
    let diagnosis: string | undefined;
    try {
      const found = diagnoseTerminalLogsDetailed(this.dirFor(login), (live.launchedAt ?? 0) - LOG_CLOCK_SLACK_MS);
      diagnosis = found ? this.explain(login, live, found) : undefined;
    } catch (err) {
      // Diagnostics must never break the timeout path (it runs off a timer).
      logger.warn("Could not read the terminal logs", { login, error: (err as Error).message });
    }
    const reason =
      `No EA connected for ${login} within ${seconds}s (${EA_FILE} was installed). ` +
      `${this.describeHandshakes(login, live.launchedAt ?? 0)} ` +
      (diagnosis ??
        "Check the password and server, and the terminal's Experts tab log (Algo Trading and 127.0.0.1 are " +
          "pre-set in config/common.ini unless TERMINAL_AUTO_CONFIGURE_EXPERTS=false).") +
      // Can't be read from the logs, so it is only ever offered as a possibility.
      (this.elevated === false
        ? " If MetaTrader 5 was installing an update, it may be waiting for administrator permission on the VPS desktop: " +
          "this bridge runs without administrator rights (setup-windows.ps1 -RunElevated)."
        : "");
    await this.failStart(login, live, reason);
  }

  /** Shared end of a start that is not going to produce an EA: the timeout path and the early-failure path. */
  private async failStart(login: string, live: LiveState, reason: string): Promise<void> {
    if (live.loginTimer) clearTimeout(live.loginTimer);
    if (live.earlyTimer) clearInterval(live.earlyTimer);
    live.loginTimer = undefined;
    live.earlyTimer = undefined;
    this.deleteIni(login);

    if (!live.adding) {
      this.setState(login, "not_connected", reason);
      return;
    }

    // A first-time add that never connected: stop what we started and forget
    // the account, so the trader can simply add it again with corrected
    // details. The cloned folder is kept and reused by that retry.
    logger.warn("New account never connected; removing it", { login, reason });
    try {
      await this.killManaged(login);
    } catch (err) {
      logger.warn("Could not stop the failed terminal", { login, error: (err as Error).message });
    }
    const record = this.records.get(login);
    this.records.delete(login);
    this.live.delete(login);
    // Runs off a timer: a throw here would be an unhandled rejection, which
    // index.ts treats as fatal. A stale registry entry is far cheaper than
    // a bridge restart -- it only means the next startup relaunches it.
    try {
      this.saveRegistry();
    } catch (err) {
      logger.error("Could not update the managed-terminal registry", { error: (err as Error).message });
    }
    if (record) this.emitPayload({ ...this.describe(record), state: "failed", lastError: reason });
  }

  /**
   * Copies the template into this login's folder the first time; later adds of
   * the same login reuse it.
   *
   * The copy is built in `<login>.partial` and renamed into place only when
   * every file made it, so a failure (a locked file, a full disk) can never
   * leave a half-copied folder that already contains terminal64.exe and would
   * be mistaken for a finished clone on the retry.
   */
  private async ensureClone(login: string, onProgress: (percent: number) => void): Promise<void> {
    const dir = this.dirFor(login);
    if (!fs.existsSync(path.join(dir, TERMINAL_EXE))) {
      const template = this.options.templateDir!;
      const partial = `${dir}${PARTIAL_SUFFIX}`;
      fs.mkdirSync(this.options.rootDir, { recursive: true });
      // Leftovers of an earlier failed attempt (no terminal64.exe, so never a usable clone).
      fs.rmSync(partial, { recursive: true, force: true });
      fs.rmSync(dir, { recursive: true, force: true });
      // Never copy the template while a newer MT5 build is being swapped into
      // it. Re-checked after each wait; the increment right after the loop
      // runs before anything else can claim the template.
      while (this.templateUpdate) await this.templateUpdate;
      this.cloning++;
      try {
        const files = collectCloneFiles(template);
        let lastEmit = 0;
        for (const [index, rel] of files.entries()) {
          const target = path.join(partial, rel);
          await fs.promises.mkdir(path.dirname(target), { recursive: true });
          await fs.promises.copyFile(path.join(template, rel), target);
          const now = this.now();
          if (now - lastEmit >= PROGRESS_EMIT_INTERVAL_MS) {
            lastEmit = now;
            onProgress(Math.floor(((index + 1) / files.length) * 100));
          }
        }
        fs.renameSync(partial, dir);
        onProgress(100);
      } catch (err) {
        fs.rmSync(partial, { recursive: true, force: true });
        const code = (err as NodeJS.ErrnoException).code;
        const hint =
          code === "EBUSY" || code === "EPERM"
            ? " -- a file in the template is locked; close MetaTrader 5 in TERMINAL_TEMPLATE_DIR (and any antivirus scan of it) and retry."
            : "";
        throw new ProvisioningError("PROVISIONING_FAILED", `Cloning the template failed: ${(err as Error).message}${hint}`);
      } finally {
        this.cloning--;
      }
    }
    if (!fs.existsSync(path.join(dir, TERMINAL_EXE))) {
      throw new ProvisioningError("PROVISIONING_FAILED", `Cloning the template into ${dir} produced no ${TERMINAL_EXE}.`);
    }
  }

  /** Marks `record` as "starting" on `stage` and pushes it to the app. Works before the record is registered (a clone in progress). */
  private reportStage(record: TerminalRecord, stage: ManagedTerminalStage, progress: number | undefined, adding: boolean): void {
    const live = this.live.get(record.login) ?? { state: "starting" as const, adding };
    live.state = "starting";
    live.lastError = undefined;
    live.stage = stage;
    live.progress = progress;
    this.live.set(record.login, live);
    this.emitPayload(this.describe(record));
  }

  /** Stops every process running this login's clone, and waits for them to go. */
  private async killManaged(login: string): Promise<void> {
    const exe = this.exePathFor(login);
    const pids = await this.options.ops.findPids(exe);
    if (pids.length === 0) return;
    for (const pid of pids) this.options.ops.kill(pid);
    const deadline = this.now() + KILL_WAIT_MS;
    for (;;) {
      if ((await this.options.ops.findPids(exe)).length === 0) return;
      if (this.now() >= deadline) break;
      await new Promise((resolve) => setTimeout(resolve, KILL_POLL_MS));
    }
    throw new ProvisioningError("PROVISIONING_FAILED", `The terminal for ${login} did not stop within ${KILL_WAIT_MS / 1000}s.`);
  }

  private deleteIni(login: string): void {
    const live = this.live.get(login);
    if (live?.iniTimer) {
      clearTimeout(live.iniTimer);
      live.iniTimer = undefined;
    }
    try {
      fs.rmSync(path.join(this.dirFor(login), STARTUP_INI), { force: true });
    } catch (err) {
      logger.error("Could not delete a startup ini that may hold a password", { login, error: (err as Error).message });
    }
  }

  private saveRegistry(): void {
    const body = JSON.stringify({ version: 1, terminals: [...this.records.values()] }, null, 2);
    fs.mkdirSync(path.dirname(this.options.registryPath), { recursive: true });
    const tmp = `${this.options.registryPath}.tmp`;
    // 0o600: the registry may hold a plaintext password in testing mode. (Windows
    // ignores the mode bits, so this alone is not protection -- see TODO(security).)
    fs.writeFileSync(tmp, body, { mode: 0o600 });
    fs.renameSync(tmp, this.options.registryPath);
  }

  private setState(login: string, state: ManagedTerminalState, lastError?: string): void {
    const live = this.live.get(login) ?? { state, adding: false };
    live.state = state;
    live.lastError = lastError;
    live.stage = undefined;
    live.progress = undefined;
    this.live.set(login, live);
    this.emit(login);
  }

  private emit(login: string): void {
    const record = this.records.get(login);
    if (record) this.emitPayload(this.describe(record));
  }

  private emitPayload(payload: ManagedTerminalPayload): void {
    for (const listener of this.listeners) listener(payload);
  }

  private describe(record: TerminalRecord): ManagedTerminalPayload {
    const live = this.live.get(record.login);
    const state = record.standby ? "stopped" : (live?.state ?? (this.isConnected(record.login) ? "running" : "not_connected"));
    return {
      login: record.login,
      server: record.server,
      preset: record.preset,
      state,
      addedAt: record.addedAt,
      ...(record.standby ? { standby: true } : { lastError: live?.lastError }),
      ...(state === "starting" && live?.stage ? { stage: live.stage, progress: live.progress } : {}),
    };
  }

  private isConnected(login: string): boolean {
    return this.options.connectedAccounts().some((accountId) => loginOfAccountId(accountId) === login);
  }

  private addsInFlight(): number {
    return [...this.busy].filter((login) => !this.records.has(login)).length;
  }

  private dirFor(login: string): string {
    return path.join(this.options.rootDir, login);
  }

  private exePathFor(login: string): string {
    return path.join(this.dirFor(login), TERMINAL_EXE);
  }
}

/**
 * spawn() options for a clone's terminal64.exe. `windowsVerbatimArguments`
 * because the args carry their own quoting (`/config:"<path>"`, the form
 * run-headless.ps1 passes) and Node's automatic quoting would wrap the whole
 * argument instead. Verbatim applies to argv[0] as well, though: left to
 * Node, the executable's path goes onto the command line unquoted, and a
 * path with a space in it (C:\Users\John Smith\..., C:\MT5 Accounts\...)
 * splits into two arguments for MT5's own parser. So argv0 carries its own
 * quotes; the process is still started from the plain path.
 */
export function terminalSpawnOptions(exePath: string, cwd: string): SpawnOptions {
  return {
    cwd,
    detached: true,
    stdio: "ignore",
    windowsVerbatimArguments: true,
    argv0: `"${exePath}"`,
  };
}

/**
 * Real process handling, Windows only (MT5 on a VPS). `findPids` matches on
 * the full executable path, which is unique per clone -- that is what keeps
 * kill() away from every terminal this bridge didn't start.
 */
export const windowsProcessOps: TerminalProcessOps = {
  launch(exePath, args, cwd) {
    const child = spawn(exePath, args, terminalSpawnOptions(exePath, cwd));
    child.unref();
    return {
      pid: child.pid,
      onExit: (callback) => {
        child.on("exit", (code) => callback(code));
        child.on("error", (err) => {
          logger.error("Managed terminal failed to start", { exePath, error: err.message });
          callback(null);
        });
      },
    };
  },
  findPids(exePath) {
    const literal = exePath.replace(/'/g, "''");
    const script =
      "Get-Process -Name terminal64 -ErrorAction SilentlyContinue | " +
      `Where-Object { $_.Path -eq '${literal}' } | ForEach-Object { $_.Id }`;
    return new Promise((resolve) => {
      execFile("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script], (err, stdout) => {
        if (err) {
          logger.warn("Could not list terminal processes", { error: err.message });
          resolve([]);
          return;
        }
        resolve(
          stdout
            .split(/\s+/)
            .map((s) => Number(s))
            .filter((n) => Number.isInteger(n) && n > 0)
        );
      });
    });
  },
  kill(pid) {
    try {
      process.kill(pid);
    } catch (err) {
      logger.warn("Could not stop terminal process", { pid, error: (err as Error).message });
    }
  },
  isElevated() {
    // The same test setup-windows.ps1's Test-IsAdmin makes. A child process
    // runs with this process's token, so it answers for the bridge itself.
    const script =
      "([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent())" +
      ".IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)";
    return new Promise((resolve) => {
      const options = { timeout: 15_000, windowsHide: true };
      execFile("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script], options, (err, stdout) => {
        if (err) {
          logger.warn("Could not tell whether the bridge has administrator rights", { error: err.message });
          resolve(undefined);
          return;
        }
        const answer = stdout.trim().toLowerCase();
        resolve(answer === "true" ? true : answer === "false" ? false : undefined);
      });
    });
  },
};

export function createTerminalProvisioner(connectedAccounts: () => string[]): TerminalProvisioner {
  // %ProgramW6432% is the 64-bit Program Files even for a 32-bit process; usually the same folder.
  const programFiles = [envString("ProgramFiles"), envString("ProgramW6432")].filter((dir): dir is string => dir !== undefined);
  return new TerminalProvisioner({
    ...config.terminals,
    platform: process.platform,
    ops: windowsProcessOps,
    connectedAccounts,
    appDataDir: envString("APPDATA"),
    programFilesDirs: [...new Set(programFiles)],
  });
}
