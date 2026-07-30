import "dotenv/config";
import path from "node:path";

const isProd = process.env.NODE_ENV === "production";

const hmacSecret = process.env.HMAC_SECRET;
if (!hmacSecret) {
  if (isProd) {
    throw new Error("HMAC_SECRET must be set in production");
  }
  // eslint-disable-next-line no-console
  console.warn(
    "[config] HMAC_SECRET not set - using an insecure development default. Do not use this in production."
  );
}

export const config = {
  env: process.env.NODE_ENV ?? "development",
  wss: {
    port: Number(process.env.WSS_PORT ?? 8443),
    tlsCertPath: path.resolve(process.env.TLS_CERT_PATH ?? "./certs/server.crt"),
    tlsKeyPath: path.resolve(process.env.TLS_KEY_PATH ?? "./certs/server.key"),
  },
  tcp: {
    host: process.env.TCP_HOST ?? "127.0.0.1",
    port: Number(process.env.TCP_PORT ?? 5555),
  },
  hmac: {
    secret: hmacSecret ?? "dev-only-insecure-secret-change-me",
    maxSkewMs: Number(process.env.HMAC_MAX_SKEW_MS ?? 3000),
  },
  heartbeat: {
    intervalMs: Number(process.env.HEARTBEAT_INTERVAL_MS ?? 3000),
  },
  logging: {
    // pino level name: "debug" | "info" | "warn" | "error" (also accepts
    // "trace"/"fatal"/"silent", pino's full level set).
    level: process.env.LOG_LEVEL ?? (isProd ? "info" : "debug"),
  },
  sentry: {
    // Unset disables Sentry entirely (index.ts skips Sentry.init) -- error
    // reporting is opt-in via deployment config, never required to run the
    // bridge locally.
    dsn: process.env.SENTRY_DSN,
  },
  risk: {
    // Hard ceiling on DEPLOY_STRATEGY_X's totalRiskPercent, enforced by the
    // bridge independent of (and in addition to) the EA's own hard lot cap
    // (CLAUDE.md: "Enforce hard position-size limits ... inside the MQL5 EA
    // directly" -- this is the bridge-side layer of that same defense).
    maxGridRiskPercent: Number(process.env.MAX_GRID_RISK_PERCENT ?? 15),
    // Max-slippage guard (risk/slippageGuard.ts): rejects EXECUTE_ORDER if
    // its client-observed price has drifted more than this many pips from
    // the broker's live tick by the time it reaches the bridge.
    maxSlippagePips: Number(process.env.MAX_SLIPPAGE_PIPS ?? 10),
    // Max-drawdown guard (risk/drawdownGuard.ts): hard-blocks new
    // EXECUTE_ORDER/DEPLOY_STRATEGY_X commands once an account's floating
    // loss exceeds this percent of its balance.
    maxDrawdownPercent: Number(process.env.MAX_DRAWDOWN_PERCENT ?? 5),
  },
} as const;
