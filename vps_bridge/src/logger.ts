import pino from "pino";
import { config } from "./config";

const root = pino({
  level: config.logging.level,
  timestamp: pino.stdTimeFunctions.isoTime,
});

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
