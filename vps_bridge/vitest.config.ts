import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "node",
    // Applied before each test file's modules are evaluated -- config.ts
    // reads these once at import time, and ES module imports are hoisted
    // ahead of any in-file `process.env.X = ...` assignment, so setting
    // them here (rather than at the top of a test file) is required for
    // them to actually take effect.
    env: {
      NODE_ENV: "test",
      HMAC_SECRET: "test-only-secret-do-not-use-in-production",
      JWT_SECRET: "test-only-jwt-secret-do-not-use-in-production",
      TCP_HOST: "127.0.0.1",
      TCP_PORT: "15599",
      TCP_ALLOWED_IPS: "127.0.0.1,::1",
      MAX_GRID_RISK_PERCENT: "10",
      MAX_SLIPPAGE_PIPS: "10",
      MAX_DRAWDOWN_PERCENT: "5",
      MIN_FREE_MARGIN_RATIO_PERCENT: "300",
      MAX_DAILY_LOSS_MONEY: "500",
      MAX_ACCOUNT_DRAWDOWN_PERCENT: "10",
      MAX_ZVWAP_CONSECUTIVE_LOSSES: "3",
      ADX_TREND_THRESHOLD: "25",
      REGIME_STALE_AFTER_MS: "300000",
      STRUCTURE_STALE_AFTER_MS: "900000",
    },
  },
});
