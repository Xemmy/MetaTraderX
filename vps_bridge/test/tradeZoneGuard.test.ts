import { describe, expect, it } from "vitest";
import { checkTradeZoneCapability, checkTradeZoneGeometry, checkTradeZoneNotBroadcast } from "../src/risk/tradeZoneGuard";
import { diffTradeZones, indexZones, narrowTradeZonesStatus } from "../src/alerts/tradeZoneAlerts";
import type { TradeZoneStatusEntry } from "../src/schemas/types";

const buy = { symbol: "XAUUSD", direction: "BUY_ZONE" as const, lowerPrice: 2310, upperPrice: 2320, stopLoss: 2307.5, takeProfit: 2345 };
const sell = { symbol: "XAUUSD", direction: "SELL_ZONE" as const, lowerPrice: 2360, upperPrice: 2370, stopLoss: 2372.5, takeProfit: 2335 };

describe("checkTradeZoneGeometry", () => {
  it("accepts a valid Buy and Sell zone", () => {
    expect(checkTradeZoneGeometry(buy).allowed).toBe(true);
    expect(checkTradeZoneGeometry(sell).allowed).toBe(true);
  });

  it("refuses top <= bottom", () => {
    expect(checkTradeZoneGeometry({ ...buy, upperPrice: 2310 }).allowed).toBe(false);
    expect(checkTradeZoneGeometry({ ...buy, upperPrice: 2300 }).allowed).toBe(false);
  });

  it("requires the stop strictly beyond the far edge", () => {
    expect(checkTradeZoneGeometry({ ...buy, stopLoss: 2310 }).allowed).toBe(false);
    expect(checkTradeZoneGeometry({ ...buy, stopLoss: 2309.99 }).allowed).toBe(true);
    expect(checkTradeZoneGeometry({ ...sell, stopLoss: 2370 }).allowed).toBe(false);
    expect(checkTradeZoneGeometry({ ...sell, stopLoss: 2370.01 }).allowed).toBe(true);
  });

  it("requires the take profit beyond the near edge", () => {
    expect(checkTradeZoneGeometry({ ...buy, takeProfit: 2320 }).allowed).toBe(false);
    expect(checkTradeZoneGeometry({ ...buy, takeProfit: 2320.01 }).allowed).toBe(true);
    expect(checkTradeZoneGeometry({ ...sell, takeProfit: 2360 }).allowed).toBe(false);
    expect(checkTradeZoneGeometry({ ...sell, takeProfit: 2359.99 }).allowed).toBe(true);
  });

  it("refuses an expiry in the past", () => {
    expect(checkTradeZoneGeometry({ ...buy, expiresAt: 1000 }, { now: 2000 }).allowed).toBe(false);
    expect(checkTradeZoneGeometry({ ...buy, expiresAt: 3000 }, { now: 2000 }).allowed).toBe(true);
  });

  describe("market reading (fails open without a tick for the symbol)", () => {
    it("refuses a Buy zone the ask is already at or inside", () => {
      expect(checkTradeZoneGeometry(buy, { tick: { symbol: "XAUUSD", bid: 2319, ask: 2320 } }).allowed).toBe(false);
      expect(checkTradeZoneGeometry(buy, { tick: { symbol: "XAUUSD", bid: 2338, ask: 2338.1 } }).allowed).toBe(true);
    });

    it("refuses a Sell zone the bid is already at or inside", () => {
      expect(checkTradeZoneGeometry(sell, { tick: { symbol: "XAUUSD", bid: 2360, ask: 2360.1 } }).allowed).toBe(false);
      expect(checkTradeZoneGeometry(sell, { tick: { symbol: "XAUUSD", bid: 2338, ask: 2338.1 } }).allowed).toBe(true);
    });

    it("ignores a tick for another symbol and a missing tick", () => {
      expect(checkTradeZoneGeometry(buy, { tick: { symbol: "EURUSD", bid: 1, ask: 1 } }).allowed).toBe(true);
      expect(checkTradeZoneGeometry(buy, {}).allowed).toBe(true);
    });
  });
});

describe("capability and broadcast guards", () => {
  it("fails closed when no TRADE_ZONES_STATUS has been seen", () => {
    expect(checkTradeZoneCapability(false).allowed).toBe(false);
    expect(checkTradeZoneCapability(true).allowed).toBe(true);
  });

  it("refuses the Trade Copier broadcast", () => {
    expect(checkTradeZoneNotBroadcast(true).allowed).toBe(false);
    expect(checkTradeZoneNotBroadcast(false).allowed).toBe(true);
  });
});

const entry = (over: Partial<TradeZoneStatusEntry> = {}): TradeZoneStatusEntry => ({
  zoneId: "tz-1",
  symbol: "XAUUSD",
  direction: "BUY_ZONE",
  lowerPrice: 2310,
  upperPrice: 2320,
  state: "PENDING",
  distancePips: 180,
  tranchesPlanned: 3,
  tranchesFilled: 0,
  openVolume: 0,
  stopLoss: 2307.5,
  takeProfit: 2345,
  totalRiskPercent: 1,
  floatingPnl: 0,
  alert: true,
  reentries: 2,
  reentriesUsed: 0,
  ...over,
});
const frame = (...zones: TradeZoneStatusEntry[]) => ({ zones, timestamp: 1 });

describe("diffTradeZones", () => {
  it("produces nothing for the first frame seen (a bridge restart is not news)", () => {
    expect(diffTradeZones(undefined, frame(entry({ state: "ACTIVE" })))).toEqual({ alerts: [], reentryPlacements: 0 });
  });

  it("alerts once on the edge into APPROACHING and ACTIVE, only when alert is on", () => {
    const prev = indexZones(frame(entry()));
    expect(diffTradeZones(prev, frame(entry({ state: "APPROACHING" }))).alerts.map((a) => a.state)).toEqual(["APPROACHING"]);
    expect(diffTradeZones(indexZones(frame(entry({ state: "APPROACHING" }))), frame(entry({ state: "APPROACHING" }))).alerts).toEqual([]);
    expect(diffTradeZones(prev, frame(entry({ state: "ACTIVE" }))).alerts.map((a) => a.state)).toEqual(["ACTIVE"]);
    expect(diffTradeZones(prev, frame(entry({ state: "APPROACHING", alert: false }))).alerts).toEqual([]);
  });

  it("counts a reentry placement when reentriesUsed increases", () => {
    const prev = indexZones(frame(entry({ state: "ACTIVE", reentriesUsed: 1 })));
    expect(diffTradeZones(prev, frame(entry({ state: "PENDING", reentriesUsed: 2 }))).reentryPlacements).toBe(1);
    expect(diffTradeZones(prev, frame(entry({ state: "PENDING", reentriesUsed: 1 }))).reentryPlacements).toBe(0);
  });

  it("ignores a zone it never saw before", () => {
    const prev = indexZones(frame(entry({ zoneId: "tz-other" })));
    expect(diffTradeZones(prev, frame(entry({ state: "ACTIVE" }))).alerts).toEqual([]);
  });
});

describe("narrowTradeZonesStatus", () => {
  it("drops entries without a zoneId or state, and frames without a zones array", () => {
    expect(narrowTradeZonesStatus({ zones: [entry(), { state: "X" }, null, { zoneId: "tz-2" }], timestamp: 5 })?.zones).toHaveLength(1);
    expect(narrowTradeZonesStatus({ zones: "x", timestamp: 5 })).toBeUndefined();
    expect(narrowTradeZonesStatus({ zones: [] })).toBeUndefined();
    expect(narrowTradeZonesStatus(null)).toBeUndefined();
  });
});
