type Level = "debug" | "info" | "warn" | "error";

function log(level: Level, scope: string, message: string, meta?: Record<string, unknown>): void {
  const entry = {
    ts: new Date().toISOString(),
    level,
    scope,
    message,
    ...(meta ? { meta } : {}),
  };
  const line = JSON.stringify(entry);
  if (level === "error") console.error(line);
  else if (level === "warn") console.warn(line);
  else console.log(line);
}

export interface Logger {
  debug: (message: string, meta?: Record<string, unknown>) => void;
  info: (message: string, meta?: Record<string, unknown>) => void;
  warn: (message: string, meta?: Record<string, unknown>) => void;
  error: (message: string, meta?: Record<string, unknown>) => void;
}

export function createLogger(scope: string): Logger {
  return {
    debug: (message, meta) => log("debug", scope, message, meta),
    info: (message, meta) => log("info", scope, message, meta),
    warn: (message, meta) => log("warn", scope, message, meta),
    error: (message, meta) => log("error", scope, message, meta),
  };
}
