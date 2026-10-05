import * as fs from "node:fs";
import * as path from "node:path";
import pino from "pino";
import { config } from "./config";

/**
 * Keeps one previous log: renames `file` to `file.1` once it exceeds
 * `maxBytes`. Best-effort -- on Windows a file another process still holds
 * open (the supervisor and the bridge share one log) can't be renamed, and
 * failing to roll must never stop the bridge from starting.
 */
export function rollLogFileIfLarge(file: string, maxBytes: number): boolean {
  try {
    if (maxBytes <= 0 || fs.statSync(file).size <= maxBytes) return false;
    fs.renameSync(file, `${file}.1`);
    return true;
  } catch {
    return false;
  }
}

function buildDestination(): pino.DestinationStream | pino.MultiStreamRes {
  const file = config.logging.file;
  if (!file) return pino.destination(1);
  const resolved = path.resolve(file);
  try {
    fs.mkdirSync(path.dirname(resolved), { recursive: true });
    rollLogFileIfLarge(resolved, config.logging.maxFileBytes);
    return pino.multistream([
      { level: config.logging.level as pino.Level, stream: pino.destination(1) },
      // sync: the "Uncaught exception" line written just before index.ts's
      // process.exit must reach disk -- an async buffer would lose exactly
      // the crash report this file exists for.
      { level: config.logging.level as pino.Level, stream: pino.destination({ dest: resolved, sync: true, append: true }) },
    ]);
  } catch (err) {
    // eslint-disable-next-line no-console
    console.warn(`Log file ${resolved} unavailable, logging to stdout only: ${String(err)}`);
    return pino.destination(1);
  }
}

const root = pino(
  {
    level: config.logging.level,
    timestamp: pino.stdTimeFunctions.isoTime,
  },
  buildDestination()
);

export interface Logger {
  debug: (message: string, meta?: Record<string, unknown>) => void;
  info: (message: string, meta?: Record<string, unknown>) => void;
  warn: (message: string, meta?: Record<string, unknown>) => void;
  error: (message: string, meta?: Record<string, unknown>) => void;
}

/** Scoped structured JSON logger (pino) -- `scope` tags every line (e.g. "wss", "tcp", "relay") so log lines can be filtered per subsystem. */
export function createLogger(scope: string): Logger {
  const child = root.child({ scope });
  return {
    debug: (message, meta) => child.debug(meta ?? {}, message),
    info: (message, meta) => child.info(meta ?? {}, message),
    warn: (message, meta) => child.warn(meta ?? {}, message),
    error: (message, meta) => child.error(meta ?? {}, message),
  };
}
