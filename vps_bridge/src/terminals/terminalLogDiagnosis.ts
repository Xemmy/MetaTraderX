import * as fs from "node:fs";
import * as path from "node:path";

/**
 * Reads back the logs a managed terminal wrote while we waited for its EA, so
 * a failed add can say *why* instead of only "no EA connected". MT5 writes
 * logs/YYYYMMDD.log (Journal) and MQL5/Logs/YYYYMMDD.log (Experts) as UTF-16LE
 * (some builds write UTF-8), so both are decoded by BOM/NUL sniffing.
 */

const TAIL_BYTES = 64 * 1024;

/** Newest *.log under `dir`, or undefined when the folder or any log is missing. */
function newestLog(dir: string): string | undefined {
  let names: string[];
  try {
    names = fs.readdirSync(dir).filter((n) => n.toLowerCase().endsWith(".log"));
  } catch {
    return undefined;
  }
  let best: { file: string; mtime: number } | undefined;
  for (const name of names) {
    const file = path.join(dir, name);
    try {
      const mtime = fs.statSync(file).mtimeMs;
      if (!best || mtime > best.mtime) best = { file, mtime };
    } catch {
      // Raced with the terminal rotating the file; skip it.
    }
  }
  return best?.file;
}

export function decodeLogBuffer(buf: Buffer): string {
  if (buf.length >= 2 && buf[0] === 0xff && buf[1] === 0xfe) return buf.subarray(2).toString("utf16le");
  // UTF-16LE of ASCII text has a NUL in every second byte.
  const sample = buf.subarray(0, Math.min(buf.length, 64));
  let nuls = 0;
  for (let i = 1; i < sample.length; i += 2) if (sample[i] === 0) nuls++;
  if (sample.length >= 4 && nuls >= sample.length / 4) return buf.toString("utf16le");
  return buf.toString("utf8");
}

/** Last `maxLines` lines of the newest log in `dir`; empty when unreadable. */
export function tailNewestLog(dir: string, maxLines = 20): string[] {
  const file = newestLog(dir);
  if (!file) return [];
  try {
    const fd = fs.openSync(file, "r");
    try {
      const size = fs.fstatSync(fd).size;
      // Keep the read start 2-byte aligned so UTF-16 pairs are not split.
      const start = Math.max(0, size - TAIL_BYTES) & ~1;
      const buf = Buffer.alloc(size - start);
      fs.readSync(fd, buf, 0, buf.length, start);
      // A tail read loses the BOM; decodeLogBuffer falls back to NUL sniffing.
      const lines = decodeLogBuffer(buf).split(/\r?\n/).filter((l) => l.trim().length > 0);
      return lines.slice(-maxLines);
    } finally {
      fs.closeSync(fd);
    }
  } catch {
    return [];
  }
}

/**
 * One-line explanation from Journal + Experts log lines, most specific first.
 * Returns undefined when nothing recognisable was logged.
 */
export function diagnoseLogLines(journal: string[], experts: string[]): string | undefined {
  return diagnoseLogLinesDetailed(journal, experts)?.message;
}

/**
 * How final a diagnosis is, so a caller polling a still-starting terminal
 * knows when to stop waiting:
 *   login_rejected   the broker answered and said no -- final at any time.
 *   no_login_attempt EA loaded, no login line yet -- final only once the
 *                    terminal has had long enough to log in (the caller decides).
 *   other            everything else; keep waiting for the EA.
 */
export type DiagnosisKind = "login_rejected" | "no_login_attempt" | "other";

export function diagnoseLogLinesDetailed(
  journal: string[],
  experts: string[]
): { message: string; kind: DiagnosisKind } | undefined {
  const all = [...journal, ...experts];
  const has = (re: RegExp): boolean => all.some((l) => re.test(l));

  if (has(/invalid account|authorization failed/i)) {
    return {
      kind: "login_rejected",
      message: "The terminal could not log in (invalid account or authorization failed): check the login, password and server.",
    };
  }
  if (has(/no connection|network problem|connection .*failed/i) && !has(/authorized on/i)) {
    return { kind: "other", message: "The terminal could not reach the broker server: check the server name and the VPS's network." };
  }
  // 4014 is MT5 itself refusing the call (host not in "Allow WebRequest for
  // listed URL"), not the bridge being down -- the fix is in the terminal.
  if (has(/SocketConnect .* failed, err=4014/i)) {
    return { kind: "other", message: "MetaTrader blocked the EA's connection to the bridge (error 4014): in that terminal open Tools > Options > Expert Advisors, tick Allow WebRequest for listed URL and add 127.0.0.1." };
  }
  if (has(/SocketConnect .* failed/i)) {
    return { kind: "other", message: "The EA loaded but could not reach vps_bridge: check TCP_PORT and the EA's bridge host/port." };
  }
  // The Journal's own record of the EA, newest wins: MT5 re-initialises an
  // expert when the account logs in, so a cancelled first init followed by a
  // fresh load is normal and must not be reported as the failure.
  const eaEvents = journal.filter((l) => /expert BridgeEA .*(loaded successfully|removed)|initializing of BridgeEA .*failed/i.test(l));
  const lastEa = eaEvents.at(-1);
  if (lastEa && /initializing of BridgeEA .*failed/i.test(lastEa)) {
    return { kind: "other", message: `BridgeEA failed to initialise (${lastEa.replace(/^.*?(initializing of)/i, "$1").trim()}): check the terminal's Experts tab.` };
  }
  // The ini's Login/Server only become a session once the terminal reaches
  // the broker. With a server missing from config/servers.dat (a template
  // that never saw this broker) the terminal makes no attempt at all -- no
  // "authorized", no "no connection" -- and the EA runs without an account.
  if (lastEa && /loaded successfully/i.test(lastEa) && !has(/authorized on/i)) {
    return { kind: "no_login_attempt", message: "The terminal never logged in to the broker (its Journal has no login attempt), so the server is probably unknown to it: in the template terminal use File > Open an Account, search the broker, log in to this server once, close it, then retry (the bridge copies the updated server list into this account's terminal)." };
  }
  if (lastEa && /loaded successfully/i.test(lastEa)) {
    return { kind: "other", message: "The terminal logged in and BridgeEA loaded on its chart but never completed its handshake with the bridge: check the terminal's Experts tab for BridgeEA lines." };
  }
  if (has(/symbol .*not found|unknown symbol|cannot (?:open|load) .*symbol/i)) {
    return { kind: "other", message: "The chart symbol does not exist on this server (brokers like Exness use suffixes such as EURUSDm): retry with the exact symbol from Market Watch." };
  }
  if (has(/authorized on/i)) {
    return { kind: "other", message: "The terminal logged in but BridgeEA never attached: the chart symbol is probably not available on this server (e.g. EURUSDm on Exness), so retry with the exact symbol from Market Watch." };
  }
  return undefined;
}

export function diagnoseTerminalLogs(cloneDir: string, sinceMs = 0): string | undefined {
  return diagnoseTerminalLogsDetailed(cloneDir, sinceMs)?.message;
}

/**
 * Drops lines stamped before `sinceMs` (epoch ms, terminal-local clock). A
 * clone is reused across retries and MT5 appends to one file per day, so
 * without this a retry would be diagnosed from the previous attempt's lines.
 * Lines with no leading "YYYY.MM.DD HH:MM:SS" stamp are kept.
 */
export function linesSince(lines: string[], sinceMs: number): string[] {
  return lines.filter((l) => {
    const m = /^(\d{4})\.(\d{2})\.(\d{2}) (\d{2}):(\d{2}):(\d{2})/.exec(l);
    if (!m) return true;
    const at = new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]).getTime();
    return at >= sinceMs;
  });
}

export function diagnoseTerminalLogsDetailed(
  cloneDir: string,
  sinceMs = 0
): { message: string; kind: DiagnosisKind } | undefined {
  const journal = linesSince(tailNewestLog(path.join(cloneDir, "logs"), 300), sinceMs);
  const experts = linesSince(tailNewestLog(path.join(cloneDir, "MQL5", "Logs"), 300), sinceMs);
  return diagnoseLogLinesDetailed(journal, experts);
}
