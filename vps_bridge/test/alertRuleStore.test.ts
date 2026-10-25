import fs from "fs";
import os from "os";
import path from "path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { AlertRuleStore } from "../src/alerts/alertRuleStore";
import type { AlertRuleDefinition } from "../src/schemas/types";

function rule(overrides: Partial<AlertRuleDefinition> = {}): AlertRuleDefinition {
  return {
    id: "r1",
    symbol: "EURUSD",
    kind: "priceCross",
    direction: "up",
    threshold: 1.1,
    enabled: true,
    oneShot: false,
    cooldownSeconds: 0,
    ...overrides,
  };
}

const tick = (symbol: string, mid: number) => ({ symbol, bid: mid, ask: mid, spreadPoints: 0, timestamp: 0 });

describe("AlertRuleStore", () => {
  let dir: string;
  let file: string;
  let clock: number;
  const makeStore = () => new AlertRuleStore(file, () => clock);

  beforeEach(() => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "alert-rules-"));
    file = path.join(dir, "nested", "alert-rules.json");
    clock = 1_000_000;
  });

  afterEach(() => {
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("fires on a TICK crossing, matching the symbol case-insensitively", () => {
    const store = makeStore();
    store.replaceAll([rule({ symbol: "eurusd" })]);
    expect(store.onEaFrame("acc", "TICK", tick("EURUSD", 1.09))).toEqual([]);
    const fired = store.onEaFrame("acc", "TICK", tick("EURUSD", 1.11));
    expect(fired).toHaveLength(1);
    expect(fired[0]).toMatchObject({ accountId: "acc", firedAt: clock, disabled: false });
    expect(store.onEaFrame("acc", "TICK", tick("EURUSD", 1.12))).toEqual([]);
  });

  it("ignores frames for other symbols and malformed payloads", () => {
    const store = makeStore();
    store.replaceAll([rule()]);
    expect(store.onEaFrame("acc", "TICK", tick("GBPUSD", 5))).toEqual([]);
    expect(store.onEaFrame("acc", "TICK", null)).toEqual([]);
    expect(store.onEaFrame("acc", "TICK", { symbol: "EURUSD", bid: "x" })).toEqual([]);
    expect(store.onEaFrame("acc", "ACCOUNT_INFO", tick("EURUSD", 5))).toEqual([]);
  });

  it("sums a symbol's net P&L (swap and commission included) from BASKET_STATUS", () => {
    const store = makeStore();
    store.replaceAll([rule({ kind: "pnlThreshold", direction: "down", threshold: -100 })]);
    const positions = [
      { symbol: "EURUSD", floatingPnl: -60, swap: -5, commission: -2 },
      { symbol: "eurusd", floatingPnl: -30, swap: 0, commission: -3 },
      { symbol: "GBPUSD", floatingPnl: -500, swap: 0, commission: 0 },
    ];
    const fired = store.onEaFrame("acc", "BASKET_STATUS", { positions });
    expect(fired).toHaveLength(1);
    expect(fired[0].message).toBe("EURUSD net P&L reached -100.00.");
  });

  it("reads MARKET_REGIME direction for trendFlip rules", () => {
    const store = makeStore();
    store.replaceAll([rule({ kind: "trendFlip", direction: "down" })]);
    expect(store.onEaFrame("acc", "MARKET_REGIME", { symbol: "EURUSD", direction: "DOWN" })).toHaveLength(1);
  });

  it("a one-shot rule disables itself on firing", () => {
    const store = makeStore();
    store.replaceAll([rule({ oneShot: true })]);
    const [fired] = store.onEaFrame("acc", "TICK", tick("EURUSD", 1.2));
    expect(fired.disabled).toBe(true);
    store.onEaFrame("acc", "TICK", tick("EURUSD", 1.0));
    expect(store.onEaFrame("acc", "TICK", tick("EURUSD", 1.2))).toEqual([]);
  });

  it("keeps a fired one-shot disabled when the app resyncs without having seen the fire", () => {
    const store = makeStore();
    store.replaceAll([rule({ oneShot: true })]);
    store.onEaFrame("acc", "TICK", tick("EURUSD", 1.2));

    // The app was closed: it still thinks the rule is enabled and never fired.
    const state = store.replaceAll([rule({ oneShot: true })]);
    expect(state.rules).toEqual([{ id: "r1", enabled: false, lastFiredAt: 1_000_000 }]);
  });

  it("accepts a re-enable once the app has seen the fire", () => {
    const store = makeStore();
    store.replaceAll([rule({ oneShot: true })]);
    store.onEaFrame("acc", "TICK", tick("EURUSD", 1.2));

    const state = store.replaceAll([rule({ oneShot: true, lastFiredAt: 1_000_000 })]);
    expect(state.rules[0].enabled).toBe(true);
  });

  it("a resync of an unchanged rule keeps its edge state; an edited one starts fresh", () => {
    const store = makeStore();
    store.replaceAll([rule()]);
    store.onEaFrame("acc", "TICK", tick("EURUSD", 1.2));

    store.replaceAll([rule()]);
    expect(store.onEaFrame("acc", "TICK", tick("EURUSD", 1.21))).toEqual([]);

    store.replaceAll([rule({ threshold: 1.15 })]);
    expect(store.onEaFrame("acc", "TICK", tick("EURUSD", 1.21))).toHaveLength(1);
  });

  it("drops rules missing from the snapshot", () => {
    const store = makeStore();
    store.replaceAll([rule(), rule({ id: "r2" })]);
    expect(store.replaceAll([rule({ id: "r2" })]).rules.map((r) => r.id)).toEqual(["r2"]);
    expect(store.size).toBe(1);
  });

  it("persists rules and edge state across a restart, so a met condition doesn't re-fire", () => {
    const store = makeStore();
    store.replaceAll([rule()]);
    store.onEaFrame("acc", "TICK", tick("EURUSD", 1.2));

    const restarted = makeStore();
    restarted.load();
    expect(restarted.size).toBe(1);
    expect(restarted.onEaFrame("acc", "TICK", tick("EURUSD", 1.21))).toEqual([]);
  });

  it("starts empty on a missing or corrupt file", () => {
    const missing = makeStore();
    missing.load();
    expect(missing.size).toBe(0);

    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, "{not json");
    const corrupt = makeStore();
    corrupt.load();
    expect(corrupt.size).toBe(0);
  });
});
