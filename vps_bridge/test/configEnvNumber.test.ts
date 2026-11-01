import path from "node:path";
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

describe("config string env parsing", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("treats a blank value as unset, so .env.example's blank keys get their defaults", async () => {
    vi.stubEnv("TCP_HOST", "");
    vi.stubEnv("TCP_ALLOWED_IPS", "  ");
    vi.stubEnv("TERMINALS_ROOT_DIR", "");
    vi.stubEnv("LOG_LEVEL", "");
    vi.stubEnv("TERMINAL_TEMPLATE_DIR", " ");
    const config = await loadConfig();
    expect(config.tcp.host).toBe("127.0.0.1");
    expect(config.tcp.allowedIps).toEqual(["127.0.0.1", "::1"]);
    expect(config.terminals.rootDir).toBe(path.resolve("./terminals"));
    expect(config.logging.level).not.toBe("");
    expect(config.terminals.templateDir).toBeUndefined();
  });

  it("still takes a value that is set", async () => {
    vi.stubEnv("TCP_HOST", "10.0.0.5");
    vi.stubEnv("TERMINAL_TEMPLATE_DIR", "/opt/mt5-template");
    const config = await loadConfig();
    expect(config.tcp.host).toBe("10.0.0.5");
    expect(config.terminals.templateDir).toBe(path.resolve("/opt/mt5-template"));
  });

  it("keeps a blank LOG_FILE meaning 'no log file'", async () => {
    vi.stubEnv("LOG_FILE", "");
    const config = await loadConfig();
    expect(config.logging.file).toBe("");
  });
});
