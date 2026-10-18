import { afterEach, describe, expect, it, vi } from "vitest";

async function loadConfig() {
  vi.resetModules();
  return (await import("../src/config")).config;
}

describe("config numeric env parsing", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("falls back to the default when unset or blank", async () => {
    vi.stubEnv("HMAC_MAX_SKEW_MS", "");
    vi.stubEnv("MAX_DAILY_LOSS_MONEY", "   ");
    const config = await loadConfig();
    expect(config.hmac.maxSkewMs).toBe(3000);
    expect(config.risk.maxDailyLossMoney).toBe(500);
  });

  it("still honours an explicit 0 (guard disabled on purpose)", async () => {
    vi.stubEnv("MAX_DRAWDOWN_PERCENT", "0");
    const config = await loadConfig();
    expect(config.risk.maxDrawdownPercent).toBe(0);
  });

  it("rejects a non-numeric value instead of yielding NaN", async () => {
    vi.stubEnv("HMAC_MAX_SKEW_MS", "3s");
    await expect(loadConfig()).rejects.toThrow(/HMAC_MAX_SKEW_MS/);
  });

  it("rejects Infinity", async () => {
    vi.stubEnv("MAX_DRAWDOWN_PERCENT", "Infinity");
    await expect(loadConfig()).rejects.toThrow(/MAX_DRAWDOWN_PERCENT/);
  });
});
