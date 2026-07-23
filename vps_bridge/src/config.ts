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
  risk: {
    // Hard ceiling on DEPLOY_STRATEGY_X's totalRiskPercent, enforced by the
    // bridge independent of (and in addition to) the EA's own hard lot cap
    // (CLAUDE.md: "Enforce hard position-size limits ... inside the MQL5 EA
    // directly" -- this is the bridge-side layer of that same defense).
    maxGridRiskPercent: Number(process.env.MAX_GRID_RISK_PERCENT ?? 15),
  },
} as const;
