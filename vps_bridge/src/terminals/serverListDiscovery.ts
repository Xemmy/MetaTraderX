import * as fs from "node:fs";
import * as path from "node:path";
import { decodeLogBuffer } from "./terminalLogDiagnosis";

/**
 * Finding an MT5 server list (config/servers.dat) that already knows a
 * broker's server, so ADD_ACCOUNT works without the broker first being added
 * to the template by hand.
 *
 * A terminal only logs in to a server named in its servers.dat: with the name
 * missing it makes no login attempt at all (terminalLogDiagnosis.ts's
 * no_login_attempt). Every clone starts as a copy of the template, so the
 * template's list used to be the only one an added account could get. Other
 * MT5 folders on the VPS often know the broker already -- another account's
 * terminal at the same broker, or the broker's own MT5 install -- so this
 * looks at them, READ-ONLY, and ranks each list by how sure it is to know the
 * server:
 *
 *   logged_in    that terminal's Journal shows "authorized on <server>": its
 *                list has provably reached the server.
 *   listed       the server's name appears in the servers.dat bytes. Best
 *                effort: MT5 does not document the file's format, and when the
 *                name isn't stored readably this simply never matches.
 *   broker_name  the folder is labelled with the broker's name, e.g.
 *                "C:\Program Files\Exness MetaTrader 5" for Exness-MT5Real8:
 *                the broker's own install, which comes with its servers.
 *
 * Copying servers.dat between terminals is a community workaround, not a
 * documented MT5 feature. When it does not work for a broker, a server given
 * as host:port (isServerAddress) needs no list at all.
 */

export const SERVERS_DAT = "servers.dat";
/**
 * Written next to a list this module installed, naming the server it was
 * chosen for and why. A later launch reads it back (readInstallMarker), so a
 * newer template list cannot quietly replace a list picked for this server
 * with one that may not know it.
 */
export const INSTALL_MARKER = `${SERVERS_DAT}.mtx-source`;
/** The list a clone had before one was first installed over it; kept for a manual rollback. */
export const BACKUP_SUFFIX = ".mtx-backup";
/**
 * Upper bound on folders looked at per add. Each costs a few small reads; the
 * cap only exists so a VPS crowded with installs can't stall an add.
 */
export const MAX_SERVER_LIST_SOURCES = 48;
/** Newest daily Journal files read per source (MT5 writes one per day the terminal ran). */
export const SOURCE_LOG_FILES = 7;
/** Bytes read from the end of each of those files. */
const LOG_TAIL_BYTES = 1024 * 1024;
/** A servers.dat larger than this is not searched for the name; normal ones are far smaller. */
const MAX_LIST_BYTES = 16 * 1024 * 1024;
/** Characters a server name continues with: a match followed or preceded by one is part of a longer name. */
const NAME_CHAR = /[A-Za-z0-9._-]/;

export type ServerListEvidence = "logged_in" | "listed" | "broker_name";
const EVIDENCE: readonly ServerListEvidence[] = ["logged_in", "listed", "broker_name"];

/** Higher is surer; 0 is "nothing says this list knows the server". */
export function evidenceRank(evidence: ServerListEvidence | undefined): number {
  switch (evidence) {
    case "logged_in":
      return 3;
    case "listed":
      return 2;
    case "broker_name":
      return 1;
    default:
      return 0;
  }
}

export type ServerListSourceKind = "template" | "configured" | "account" | "installed";

export interface ServerListSource {
  /** An MT5 folder holding config/servers.dat and logs/: a portable install, a clone, or a data folder. */
  dir: string;
  /** How logs and failure messages name it. */
  label: string;
  kind: ServerListSourceKind;
  /** Text that may name the broker (an install path, another account's server); what broker_name is judged on. */
  hint?: string;
}

export interface ServerListCandidate {
  source: ServerListSource;
  /** Its config/servers.dat. */
  file: string;
  mtimeMs: number;
  /** Undefined: the list exists but nothing says it knows the server. */
  evidence?: ServerListEvidence;
}

/** A list with some evidence of knowing the server: what rankServerLists returns. */
export type RankedServerList = ServerListCandidate & { evidence: ServerListEvidence };

/**
 * True for "host:port" (185.97.160.18:443, access.broker.com:443) rather
 * than a server name. MT5's startup config takes this form in [Common]
 * Server= ("address and port number of a trade server separated with a
 * colon"), and it needs no servers.dat entry, so nothing is searched for it.
 */
export function isServerAddress(server: string): boolean {
  return /^[A-Za-z0-9.-]+:[0-9]{1,5}$/.test(server.trim());
}

function escapeRegExp(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

/** True when MT5 log text records a login to `server` ("'123': authorized on Exness-MT5Real8 through ..."). */
export function logTextShowsLogin(text: string, server: string): boolean {
  const name = server.trim();
  if (!name) return false;
  return new RegExp(`authorized on\\s+${escapeRegExp(name)}(?![A-Za-z0-9._-])`, "i").test(text);
}

/**
 * True when the bytes of a servers.dat contain `server` as a whole name,
 * stored as UTF-8/ASCII or as UTF-16LE (how MT5 writes its other files), in
 * any letter case. "Whole" means not part of a longer name: Exness-MT5Real8
 * is not found inside Exness-MT5Real80.
 */
export function serverListMentions(list: Buffer, server: string): boolean {
  const name = server.trim().toLowerCase();
  if (!name) return false;
  // latin1 maps each byte to one character, so string offsets stay byte
  // offsets. Only ASCII letters are lower-cased: all a server name can hold.
  const text = list.toString("latin1").replace(/[A-Z]/g, (c) => c.toLowerCase());
  const utf16 = [...name].map((c) => `${c}\0`).join("");
  return boundedMatch(text, name, 1) || boundedMatch(text, utf16, 2);
}

function boundedMatch(text: string, needle: string, width: 1 | 2): boolean {
  const isNameUnit = (at: number): boolean =>
    at >= 0 && at + width <= text.length && NAME_CHAR.test(text[at]) && (width === 1 || text[at + 1] === "\0");
  for (let at = text.indexOf(needle); at >= 0; at = text.indexOf(needle, at + 1)) {
    if (!isNameUnit(at - width) && !isNameUnit(at + needle.length)) return true;
  }
  return false;
}

/**
 * The company part of a server name, which MT5 spells "<Company>-<Server>"
 * (Exness-MT5Real8 -> "exness", ICMarketsSC-Demo -> "icmarketssc"), as
 * lower-case letters and digits. Undefined without a dash, or when that part
 * is under 4 characters -- too short to tell one broker's folder from
 * another's.
 */
export function brokerKeyOf(server: string): string | undefined {
  const dash = server.indexOf("-");
  if (dash <= 0) return undefined;
  const key = server.slice(0, dash).toLowerCase().replace(/[^a-z0-9]/g, "");
  return key.length >= 4 ? key : undefined;
}

/** True when `hint` (an install path, another account's server) names the broker of `server`. */
export function hintNamesBroker(hint: string, server: string): boolean {
  const key = brokerKeyOf(server);
  return key !== undefined && hint.toLowerCase().replace(/[^a-z0-9]/g, "").includes(key);
}

async function isFile(file: string): Promise<boolean> {
  try {
    return (await fs.promises.stat(file)).isFile();
  } catch {
    return false;
  }
}

async function subdirs(dir: string): Promise<string[]> {
  try {
    return (await fs.promises.readdir(dir, { withFileTypes: true })).filter((e) => e.isDirectory()).map((e) => e.name);
  } catch {
    return [];
  }
}

/** The last `maxBytes` of a file, decoded like the terminal logs; undefined when unreadable. */
async function readTail(file: string, maxBytes: number): Promise<string | undefined> {
  let handle: fs.promises.FileHandle | undefined;
  try {
    handle = await fs.promises.open(file, "r");
    const { size } = await handle.stat();
    let start = Math.max(0, size - maxBytes);
    // Even offset, so a UTF-16 character is never split.
    start -= start % 2;
    const buf = Buffer.alloc(size - start);
    const { bytesRead } = await handle.read(buf, 0, buf.length, start);
    return decodeLogBuffer(buf.subarray(0, bytesRead));
  } catch {
    return undefined;
  } finally {
    try {
      await handle?.close();
    } catch {
      // Nothing useful to do; the read result already stands.
    }
  }
}

/**
 * Whether the newest `maxFiles` Journal files in `logsDir` record a login to
 * `server`. MT5 names them YYYYMMDD.log, so the name order is the date order
 * and no file needs a stat.
 */
export async function logsShowLogin(logsDir: string, server: string, maxFiles = SOURCE_LOG_FILES): Promise<boolean> {
  let names: string[];
  try {
    names = (await fs.promises.readdir(logsDir)).filter((n) => n.toLowerCase().endsWith(".log"));
  } catch {
    return false;
  }
  const dated = names.filter((n) => /^\d{8}\.log$/i.test(n));
  const ordered = (dated.length > 0 ? dated : names).sort().reverse().slice(0, maxFiles);
  for (const name of ordered) {
    const text = await readTail(path.join(logsDir, name), LOG_TAIL_BYTES);
    if (text !== undefined && logTextShowsLogin(text, server)) return true;
  }
  return false;
}

/** origin.txt in an MT5 data folder holds the path of the install it belongs to. */
async function originOf(dataDir: string): Promise<string | undefined> {
  try {
    const text = decodeLogBuffer(await fs.promises.readFile(path.join(dataDir, "origin.txt")))
      .replace(/^\uFEFF/, "")
      .trim();
    return text.length > 0 && text.length <= 512 && !/[\r\n]/.test(text) ? text : undefined;
  } catch {
    return undefined;
  }
}

/** The evidence a previous install recorded for this list, when it was chosen for `server`. */
export async function readInstallMarker(configDir: string, server: string): Promise<ServerListEvidence | undefined> {
  try {
    const parsed = JSON.parse(await fs.promises.readFile(path.join(configDir, INSTALL_MARKER), "utf8")) as {
      server?: unknown;
      evidence?: unknown;
    };
    if (typeof parsed.server !== "string" || parsed.server.trim().toLowerCase() !== server.trim().toLowerCase()) {
      return undefined;
    }
    return EVIDENCE.find((e) => e === parsed.evidence);
  } catch {
    return undefined;
  }
}

/**
 * How sure it is that `source`'s server list knows `server`, strongest check
 * first. Undefined when the folder has no servers.dat. Never writes.
 */
export async function assessServerList(
  source: ServerListSource,
  server: string,
  logFiles = SOURCE_LOG_FILES
): Promise<ServerListCandidate | undefined> {
  const file = path.join(source.dir, "config", SERVERS_DAT);
  let stat: fs.Stats;
  try {
    stat = await fs.promises.stat(file);
  } catch {
    return undefined;
  }
  if (!stat.isFile() || stat.size === 0) return undefined;
  const candidate: ServerListCandidate = { source, file, mtimeMs: stat.mtimeMs };
  if (await logsShowLogin(path.join(source.dir, "logs"), server, logFiles)) {
    candidate.evidence = "logged_in";
    return candidate;
  }
  if (stat.size <= MAX_LIST_BYTES) {
    try {
      if (serverListMentions(await fs.promises.readFile(file), server)) {
        candidate.evidence = "listed";
        return candidate;
      }
    } catch {
      // Locked by its terminal, or raced with a rewrite: no evidence either way.
    }
  }
  if (source.hint !== undefined && hintNamesBroker(source.hint, server)) candidate.evidence = "broker_name";
  return candidate;
}

export interface ServerListSourceOptions {
  templateDir?: string;
  /** TERMINALS_ROOT_DIR: one folder per account the bridge set up, including deleted ones (their folders stay). */
  rootDir: string;
  /** The login being set up; its own folder is not a source. */
  excludeLogin: string;
  /** Server of a login the bridge manages, so a sibling account at the same broker is recognised. */
  serverOfLogin: (login: string) => string | undefined;
  /** The server being looked for; accounts at the same broker are looked at first. */
  server: string;
  /** TERMINAL_SERVER_SOURCES: more MT5 folders (an install or a data folder). */
  extraDirs?: readonly string[];
  /** TERMINAL_SCAN_INSTALLED_TERMINALS: also look at MT5 installed on this machine. */
  scanInstalled?: boolean;
  /** %APPDATA%: a non-portable MT5 keeps its data (servers.dat, logs) in MetaQuotes\Terminal\<id>\. */
  appDataDir?: string;
  /** %ProgramFiles%: an install run with /portable keeps them beside terminal64.exe. */
  programFilesDirs?: readonly string[];
}

/**
 * Every MT5 folder on this machine whose server list an add may borrow,
 * likeliest first: the template, the folders the operator listed, accounts
 * at the same broker, installed MT5s, then the other accounts. Capped at
 * MAX_SERVER_LIST_SOURCES. Only directory listings and origin.txt are read.
 */
export async function collectServerListSources(options: ServerListSourceOptions): Promise<ServerListSource[]> {
  const sameBroker: ServerListSource[] = [];
  const otherAccounts: ServerListSource[] = [];
  for (const login of (await subdirs(options.rootDir)).sort()) {
    // Digits only: also leaves out <login>.partial, a clone still being copied.
    if (!/^[0-9]{1,20}$/.test(login) || login === options.excludeLogin) continue;
    const server = options.serverOfLogin(login);
    const source: ServerListSource = {
      dir: path.join(options.rootDir, login),
      label: server ? `account ${login}'s terminal (${server})` : `account ${login}'s terminal`,
      kind: "account",
      hint: server,
    };
    (server !== undefined && hintNamesBroker(server, options.server) ? sameBroker : otherAccounts).push(source);
  }

  const installed: ServerListSource[] = [];
  if (options.scanInstalled !== false) {
    if (options.appDataDir) {
      const terminalsDir = path.join(options.appDataDir, "MetaQuotes", "Terminal");
      for (const id of (await subdirs(terminalsDir)).sort()) {
        // Data folders are named by a 32-hex id; "Common" and "Community" are shared folders, not terminals.
        if (!/^[0-9A-F]{32}$/i.test(id)) continue;
        const dir = path.join(terminalsDir, id);
        const origin = await originOf(dir);
        installed.push({ dir, label: origin ? `the MT5 installed at ${origin}` : `the MT5 data folder ${id}`, kind: "installed", hint: origin });
      }
    }
    for (const base of options.programFilesDirs ?? []) {
      for (const name of (await subdirs(base)).sort()) {
        const dir = path.join(base, name);
        if (!(await isFile(path.join(dir, "terminal64.exe")))) continue;
        installed.push({ dir, label: `the MT5 installed at ${dir}`, kind: "installed", hint: name });
      }
    }
  }

  const ordered: ServerListSource[] = [
    ...(options.templateDir ? [{ dir: options.templateDir, label: "the template", kind: "template" as const }] : []),
    ...(options.extraDirs ?? []).map((dir) => ({ dir, label: dir, kind: "configured" as const, hint: dir })),
    ...sameBroker,
    ...installed,
    ...otherAccounts,
  ];
  const seen = new Set<string>();
  const sources: ServerListSource[] = [];
  for (const source of ordered) {
    const key = path.resolve(source.dir).toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    sources.push(source);
    if (sources.length >= MAX_SERVER_LIST_SOURCES) break;
  }
  return sources;
}

/**
 * The lists among `sources` with any evidence of knowing `server`, surest
 * first and, between equals, the most recently written (MT5 refreshes a
 * terminal's list when it connects). `checked` is how many lists existed.
 */
export async function rankServerLists(
  sources: readonly ServerListSource[],
  server: string
): Promise<{ candidates: RankedServerList[]; checked: number }> {
  const candidates: RankedServerList[] = [];
  let checked = 0;
  // One at a time: a handful of small reads each, and never a burst of
  // open files against terminals that may be running.
  for (const source of sources) {
    const candidate = await assessServerList(source, server);
    if (!candidate) continue;
    checked++;
    if (candidate.evidence) candidates.push({ ...candidate, evidence: candidate.evidence });
  }
  candidates.sort((a, b) => evidenceRank(b.evidence) - evidenceRank(a.evidence) || b.mtimeMs - a.mtimeMs);
  return { candidates, checked };
}

/**
 * Puts the list `from` in place as `target` (a clone's config/servers.dat).
 * It is copied beside the target and renamed over it, so a failed copy never
 * leaves a half-written list. The list it replaces is kept once as
 * servers.dat.mtx-backup -- only the first time, so a later install cannot
 * overwrite the clone's original with a borrowed one. The source's
 * timestamps are carried over so the template-newer check keeps comparing
 * like with like, and INSTALL_MARKER records what it was chosen for.
 */
export async function installServerList(
  from: string,
  target: string,
  chosen: { server: string; evidence: ServerListEvidence; source: string }
): Promise<void> {
  const configDir = path.dirname(target);
  await fs.promises.mkdir(configDir, { recursive: true });
  const backup = `${target}${BACKUP_SUFFIX}`;
  if ((await isFile(target)) && !(await isFile(backup))) await fs.promises.copyFile(target, backup);
  const tmp = `${target}.mtx-tmp`;
  try {
    await fs.promises.copyFile(from, tmp);
    const { atime, mtime } = await fs.promises.stat(from);
    await fs.promises.utimes(tmp, atime, mtime);
    await fs.promises.rename(tmp, target);
  } catch (err) {
    await fs.promises.rm(tmp, { force: true }).catch(() => undefined);
    throw err;
  }
  try {
    await fs.promises.writeFile(
      path.join(configDir, INSTALL_MARKER),
      JSON.stringify({ server: chosen.server, evidence: chosen.evidence, source: chosen.source, at: new Date().toISOString() }, null, 2)
    );
  } catch {
    // The list is in place either way. Without the marker a newer template
    // list may replace it at a later restart, which is how it worked before.
  }
}
