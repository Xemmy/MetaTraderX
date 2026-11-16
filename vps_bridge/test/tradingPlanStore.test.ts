import { afterEach, beforeEach, describe, expect, it } from "vitest";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { TradingPlanStore } from "../src/plan/tradingPlanStore";
import type { SetTradingPlanPayload, TradingPlanRules, TradingPlanStatePayload } from "../src/schemas/types";

const SEC = 1000;
const MIN = 60 * SEC;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;
/** Monday 2026-11-16 10:00 UTC. */
const T0 = Date.UTC(2026, 10, 16, 10, 0, 0);
const MIDNIGHT = Date.UTC(2026, 10, 17, 0, 0, 0);
const NEXT_MONDAY = Date.UTC(2026, 10, 23, 0, 0, 0);
const ACC = "25049779";

function plan(rules: TradingPlanRules, extra: Partial<SetTradingPlanPayload> = {}): SetTradingPlanPayload {
  return { rules, dayOffsetMinutes: 0, commitment: true, ...extra };
}

describe("TradingPlanStore", () => {
  let dir: string;
  let file: string;
  let store: TradingPlanStore;

  beforeEach(() => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "trading-plan-test-"));
    file = path.join(dir, "trading-plans.json");
    store = new TradingPlanStore(file);
  });

  afterEach(() => {
    fs.rmSync(dir, { recursive: true, force: true });
  });

  /** A store with a 10,000 account and the given rules, set at T0. */
  function withPlan(rules: TradingPlanRules, extra: Partial<SetTradingPlanPayload> = {}): void {
    store.observe(ACC, 10_000, 10_000, T0 - SEC);
    store.setPlan(ACC, plan(rules, extra), T0);
  }

  it("refuses nothing for an account without a plan", () => {
    store.observe(ACC, 10_000, 5_000, T0);
    expect(store.check(ACC, T0)).toBeUndefined();
    expect(store.state(ACC, T0)).toBeUndefined();
  });

  it("takes the day's starting balance from the reading before the plan was set", () => {
    withPlan({ dailyLossLimitPercent: 2 });
    expect(store.state(ACC, T0)?.day).toMatchObject({
      startedAt: Date.UTC(2026, 10, 16),
      endsAt: MIDNIGHT,
      startBalance: 10_000,
      entries: 0,
      refusals: 0,
      breaks: 0,
    });
  });

  it("lets entries through until a reading arrives, then starts the day from it", () => {
    store.setPlan(ACC, plan({ dailyLossLimitPercent: 2 }), T0);
    expect(store.state(ACC, T0)?.day.startBalance).toBeNull();
    expect(store.check(ACC, T0)).toBeUndefined();
    store.observe(ACC, 8_000, 8_000, T0 + SEC);
    expect(store.state(ACC, T0 + SEC)?.day.startBalance).toBe(8_000);
  });

  describe("daily loss limit", () => {
    beforeEach(() => withPlan({ dailyLossLimitPercent: 2 }));

    it("allows an entry just under the limit", () => {
      store.observe(ACC, 10_000, 9_801, T0 + SEC);
      expect(store.check(ACC, T0 + SEC)).toBeUndefined();
    });

    it("locks exactly at the limit, on equity, with balance untouched", () => {
      store.observe(ACC, 10_000, 9_800, T0 + SEC);
      expect(store.check(ACC, T0 + SEC)).toMatchObject({ code: "PLAN_DAILY_LOSS", until: MIDNIGHT });
    });

    it("stays locked after equity recovers", () => {
      store.observe(ACC, 10_000, 9_700, T0 + SEC);
      store.observe(ACC, 10_000, 10_500, T0 + 2 * SEC);
      expect(store.check(ACC, T0 + 3 * SEC)?.code).toBe("PLAN_DAILY_LOSS");
    });

    it("unlocks when the day rolls over and starts the new day from that reading", () => {
      store.observe(ACC, 9_700, 9_700, T0 + SEC);
      store.observe(ACC, 9_700, 9_700, MIDNIGHT + SEC);
      expect(store.check(ACC, MIDNIGHT + SEC)).toBeUndefined();
      expect(store.state(ACC, MIDNIGHT + SEC)?.day).toMatchObject({ startBalance: 9_700, startedAt: MIDNIGHT, refusals: 0 });
    });

    it("rolls the day at the plan's own boundary", () => {
      const s = new TradingPlanStore(path.join(dir, "offset.json"));
      s.observe(ACC, 10_000, 10_000, T0 - SEC);
      s.setPlan(ACC, plan({ dailyLossLimitPercent: 2 }, { dayOffsetMinutes: 120 }), T0);
      s.observe(ACC, 10_000, 9_700, T0 + SEC);
      // UTC+2: the day ends at 22:00 UTC.
      expect(s.check(ACC, T0 + 2 * SEC)?.until).toBe(Date.UTC(2026, 10, 16, 22, 0, 0));
      s.observe(ACC, 9_700, 9_700, Date.UTC(2026, 10, 16, 22, 0, 1));
      expect(s.check(ACC, Date.UTC(2026, 10, 16, 22, 0, 2))).toBeUndefined();
    });

    it("counts each refusal against the day", () => {
      store.observe(ACC, 10_000, 9_700, T0 + SEC);
      store.check(ACC, T0 + 2 * SEC);
      store.check(ACC, T0 + 3 * SEC);
      expect(store.state(ACC, T0 + 4 * SEC)?.day.refusals).toBe(2);
    });

    it("is still locked after a restart", async () => {
      store.observe(ACC, 10_000, 9_700, T0 + SEC);
      await store.flush();
      const restarted = new TradingPlanStore(file);
      restarted.load();
      // No reading yet since the restart: the latch alone holds the lock.
      expect(restarted.check(ACC, T0 + MIN)?.code).toBe("PLAN_DAILY_LOSS");
      expect(restarted.state(ACC, T0 + MIN)?.day.startBalance).toBe(10_000);
    });
  });

  describe("weekly loss limit", () => {
    beforeEach(() => withPlan({ weeklyLossLimitPercent: 5 }));

    it("locks at the limit and holds across days until Monday", () => {
      store.observe(ACC, 10_000, 9_500, T0 + SEC);
      expect(store.check(ACC, T0 + 2 * SEC)).toMatchObject({ code: "PLAN_WEEKLY_LOSS", until: NEXT_MONDAY });
      store.observe(ACC, 9_500, 9_900, MIDNIGHT + 2 * DAY);
      expect(store.check(ACC, MIDNIGHT + 2 * DAY + SEC)?.code).toBe("PLAN_WEEKLY_LOSS");
    });

    it("unlocks on Monday and starts the new week from that reading", () => {
      store.observe(ACC, 9_500, 9_500, T0 + SEC);
      store.observe(ACC, 9_500, 9_500, NEXT_MONDAY + SEC);
      expect(store.check(ACC, NEXT_MONDAY + 2 * SEC)).toBeUndefined();
      expect(store.state(ACC, NEXT_MONDAY + 2 * SEC)?.week).toMatchObject({ startBalance: 9_500, startedAt: NEXT_MONDAY });
    });

    it("measures from the week's start, not the day's", () => {
      store.observe(ACC, 9_700, 9_700, T0 + SEC); //            Monday: down 3%
      store.observe(ACC, 9_700, 9_700, MIDNIGHT + SEC); //      Tuesday starts at 9,700
      store.observe(ACC, 9_700, 9_490, MIDNIGHT + 2 * SEC); //  down 5.1% on the week
      expect(store.check(ACC, MIDNIGHT + 3 * SEC)?.code).toBe("PLAN_WEEKLY_LOSS");
    });
  });

  describe("maximum entries per day", () => {
    beforeEach(() => withPlan({ maxEntriesPerDay: 2 }));

    it("allows up to the limit and refuses the next", () => {
      expect(store.check(ACC, T0)).toBeUndefined();
      store.noteEntry(ACC, T0);
      expect(store.check(ACC, T0)).toBeUndefined();
      store.noteEntry(ACC, T0);
      expect(store.check(ACC, T0)).toMatchObject({ code: "PLAN_MAX_ENTRIES", until: MIDNIGHT });
    });

    it("starts counting again the next day", () => {
      store.noteEntry(ACC, T0);
      store.noteEntry(ACC, T0);
      expect(store.check(ACC, MIDNIGHT + SEC)).toBeUndefined();
      expect(store.state(ACC, MIDNIGHT + SEC)?.day.entries).toBe(0);
    });
  });

  describe("pause after losses", () => {
    beforeEach(() => withPlan({ cooldown: { afterLosses: 2, minutes: 30 } }));

    it("does not pause after one losing order", () => {
      store.noteClose(ACC, "A", -50, T0);
      expect(store.check(ACC, T0 + SEC)).toBeUndefined();
    });

    it("pauses after the second losing order, until the pause ends", () => {
      store.noteClose(ACC, "A", -50, T0);
      store.noteClose(ACC, "B", -50, T0 + MIN);
      expect(store.check(ACC, T0 + 2 * MIN)).toMatchObject({ code: "PLAN_COOLDOWN", until: T0 + 31 * MIN });
      expect(store.check(ACC, T0 + 31 * MIN - 1)?.code).toBe("PLAN_COOLDOWN");
      expect(store.check(ACC, T0 + 31 * MIN)).toBeUndefined();
    });

    it("counts three stopped-out tranches of one order as one loss", () => {
      store.noteClose(ACC, "A", -20, T0);
      store.noteClose(ACC, "A", -20, T0 + SEC);
      store.noteClose(ACC, "A", -20, T0 + 2 * SEC);
      expect(store.check(ACC, T0 + 3 * SEC)).toBeUndefined();
      expect(store.state(ACC, T0 + 3 * SEC)?.consecutiveLosses).toBe(1);
    });

    it("does not extend the pause when the same losing order closes another part", () => {
      store.noteClose(ACC, "A", -50, T0);
      store.noteClose(ACC, "B", -20, T0 + MIN);
      store.noteClose(ACC, "B", -20, T0 + 10 * MIN);
      expect(store.check(ACC, T0 + 11 * MIN)?.until).toBe(T0 + 31 * MIN);
    });

    it("pauses again when the streak grows after the pause", () => {
      store.noteClose(ACC, "A", -50, T0);
      store.noteClose(ACC, "B", -50, T0 + MIN);
      store.noteClose(ACC, "C", -50, T0 + 40 * MIN);
      expect(store.check(ACC, T0 + 41 * MIN)).toMatchObject({ code: "PLAN_COOLDOWN", until: T0 + 70 * MIN });
    });

    it("starts over after a winning order", () => {
      store.noteClose(ACC, "A", -50, T0);
      store.noteClose(ACC, "B", 80, T0 + MIN);
      store.noteClose(ACC, "C", -50, T0 + 2 * MIN);
      expect(store.check(ACC, T0 + 3 * MIN)).toBeUndefined();
      store.noteClose(ACC, "D", -50, T0 + 4 * MIN);
      expect(store.check(ACC, T0 + 5 * MIN)?.code).toBe("PLAN_COOLDOWN");
    });

    it("keeps the pause across a restart", async () => {
      store.noteClose(ACC, "A", -50, T0);
      store.noteClose(ACC, "B", -50, T0 + MIN);
      await store.flush();
      const restarted = new TradingPlanStore(file);
      restarted.load();
      expect(restarted.check(ACC, T0 + 2 * MIN)?.code).toBe("PLAN_COOLDOWN");
    });
  });

  describe("trading hours", () => {
    beforeEach(() => withPlan({ tradingHours: { windows: [{ days: [1, 2, 3, 4, 5], start: 8 * 60, end: 17 * 60 }] } }));

    it("allows an entry inside a window", () => {
      expect(store.check(ACC, T0)).toBeUndefined();
    });

    it("refuses outside, and says when the next window opens", () => {
      const evening = Date.UTC(2026, 10, 16, 17, 0, 0);
      expect(store.check(ACC, evening)).toMatchObject({ code: "PLAN_OUTSIDE_HOURS", until: Date.UTC(2026, 10, 17, 8, 0, 0) });
    });

    it("announces the window closing and opening without any order", () => {
      const seen: (string | null)[] = [];
      store.onStateChanged((state) => seen.push(state.lock?.code ?? null));
      store.observe(ACC, 10_000, 10_000, Date.UTC(2026, 10, 16, 16, 59, 59));
      store.observe(ACC, 10_000, 10_000, Date.UTC(2026, 10, 16, 17, 0, 0));
      store.observe(ACC, 10_000, 10_000, Date.UTC(2026, 10, 16, 17, 0, 1));
      expect(seen).toEqual(["PLAN_OUTSIDE_HOURS"]);
    });
  });

  describe("maximum risk per order", () => {
    beforeEach(() => withPlan({ maxRiskPerOrderPercent: 1 }));

    it("allows an order at the limit and refuses one over it", () => {
      expect(store.check(ACC, T0, { riskPercent: 1 })).toBeUndefined();
      expect(store.check(ACC, T0, { riskPercent: 1.01 })).toMatchObject({ code: "PLAN_RISK_PER_ORDER", until: null });
    });

    it("lets an order through when its risk could not be worked out", () => {
      expect(store.check(ACC, T0, { riskPercent: null })).toBeUndefined();
    });

    it("does not judge commands that are not orders", () => {
      expect(store.check(ACC, T0)).toBeUndefined();
    });

    it("is not a standing lock", () => {
      store.check(ACC, T0, { riskPercent: 5 });
      expect(store.state(ACC, T0)?.lock).toBeNull();
    });
  });

  describe("lock in a good day", () => {
    it("locks for the day at the target", () => {
      withPlan({ dayProfitLock: { targetPercent: 3 } });
      store.observe(ACC, 10_000, 10_299, T0 + SEC);
      expect(store.check(ACC, T0 + SEC)).toBeUndefined();
      store.observe(ACC, 10_000, 10_300, T0 + 2 * SEC);
      expect(store.check(ACC, T0 + 2 * SEC)).toMatchObject({ code: "PLAN_DAY_LOCKED_IN", until: MIDNIGHT });
    });

    it("with a give-back, lets the day run and locks when half the best gain is gone", () => {
      withPlan({ dayProfitLock: { targetPercent: 3, giveBackPercent: 50 } });
      store.observe(ACC, 10_000, 10_400, T0 + SEC);
      store.observe(ACC, 10_000, 10_600, T0 + 2 * SEC);
      expect(store.check(ACC, T0 + 2 * SEC)).toBeUndefined();
      store.observe(ACC, 10_000, 10_301, T0 + 3 * SEC);
      expect(store.check(ACC, T0 + 3 * SEC)).toBeUndefined();
      store.observe(ACC, 10_000, 10_300, T0 + 4 * SEC);
      expect(store.check(ACC, T0 + 4 * SEC)?.code).toBe("PLAN_DAY_LOCKED_IN");
      expect(store.state(ACC, T0 + 4 * SEC)?.day.peakGainPercent).toBe(6);
    });
  });

  describe("commitment", () => {
    it("applies a tighter limit at once", () => {
      withPlan({ dailyLossLimitPercent: 3 });
      const state = store.setPlan(ACC, plan({ dailyLossLimitPercent: 2 }), T0 + MIN);
      expect(state.plan?.rules.dailyLossLimitPercent).toBe(2);
      expect(state.pending).toBeNull();
    });

    it("holds a looser limit until the next day boundary", () => {
      withPlan({ dailyLossLimitPercent: 2 });
      const state = store.setPlan(ACC, plan({ dailyLossLimitPercent: 10 }), T0 + MIN);
      expect(state.plan?.rules.dailyLossLimitPercent).toBe(2);
      expect(state.pending).toMatchObject({ rules: { dailyLossLimitPercent: 10 }, effectiveAt: MIDNIGHT });

      store.observe(ACC, 10_000, 9_700, T0 + 2 * MIN);
      expect(store.check(ACC, T0 + 3 * MIN)?.code).toBe("PLAN_DAILY_LOSS");

      store.observe(ACC, 9_700, 9_700, MIDNIGHT + SEC);
      const next = store.state(ACC, MIDNIGHT + SEC);
      expect(next?.plan?.rules.dailyLossLimitPercent).toBe(10);
      expect(next?.pending).toBeNull();
    });

    it("cannot be used to lift a lock: loosening mid-loss changes nothing today", () => {
      withPlan({ dailyLossLimitPercent: 2 });
      store.observe(ACC, 10_000, 9_700, T0 + SEC);
      store.setPlan(ACC, plan({}), T0 + 2 * SEC); //                             remove every rule
      store.setPlan(ACC, plan({}, { commitment: false }), T0 + 3 * SEC); //      and commitment itself
      store.setPlan(ACC, plan({ dailyLossLimitPercent: 2 }, { dayOffsetMinutes: -600 }), T0 + 4 * SEC); // and move the day
      expect(store.check(ACC, T0 + 5 * SEC)).toMatchObject({ code: "PLAN_DAILY_LOSS", until: MIDNIGHT });
    });

    it("keeps a latched lock when an unrelated rule is tightened after equity recovered", () => {
      withPlan({ dailyLossLimitPercent: 2 });
      store.observe(ACC, 10_000, 9_700, T0 + SEC);
      store.observe(ACC, 10_000, 9_950, T0 + 2 * SEC);
      store.setPlan(ACC, plan({ dailyLossLimitPercent: 2, maxEntriesPerDay: 3 }), T0 + 3 * SEC);
      expect(store.check(ACC, T0 + 4 * SEC)?.code).toBe("PLAN_DAILY_LOSS");
    });

    it("cancels a waiting change when the plan in force is asked for again", () => {
      withPlan({ dailyLossLimitPercent: 2 });
      store.setPlan(ACC, plan({ dailyLossLimitPercent: 10 }), T0 + MIN);
      const state = store.setPlan(ACC, plan({ dailyLossLimitPercent: 2 }), T0 + 2 * MIN);
      expect(state.pending).toBeNull();
    });

    it("keeps a waiting change across a restart and applies it when due", async () => {
      withPlan({ dailyLossLimitPercent: 2 });
      store.setPlan(ACC, plan({ dailyLossLimitPercent: 10 }), T0 + MIN);
      await store.flush();
      const restarted = new TradingPlanStore(file);
      restarted.load();
      expect(restarted.state(ACC, T0 + 2 * MIN)?.plan?.rules.dailyLossLimitPercent).toBe(2);
      expect(restarted.state(ACC, MIDNIGHT)?.plan?.rules.dailyLossLimitPercent).toBe(10);
    });

    it("without commitment, a change applies at once and locks are judged afresh", () => {
      withPlan({ dailyLossLimitPercent: 2 }, { commitment: false });
      store.observe(ACC, 10_000, 9_700, T0 + SEC);
      expect(store.check(ACC, T0 + 2 * SEC)?.code).toBe("PLAN_DAILY_LOSS");
      store.setPlan(ACC, plan({ dailyLossLimitPercent: 10 }, { commitment: false }), T0 + 3 * SEC);
      expect(store.check(ACC, T0 + 4 * SEC)).toBeUndefined();
      // Still over a limit that was only lowered, not lifted: latched again.
      store.setPlan(ACC, plan({ dailyLossLimitPercent: 1 }, { commitment: false }), T0 + 5 * SEC);
      expect(store.check(ACC, T0 + 6 * SEC)?.code).toBe("PLAN_DAILY_LOSS");
    });

    it("lifts a weekly lock when a raised weekly limit comes due", () => {
      withPlan({ weeklyLossLimitPercent: 3 });
      store.observe(ACC, 10_000, 9_600, T0 + SEC);
      store.setPlan(ACC, plan({ weeklyLossLimitPercent: 10 }), T0 + MIN);
      expect(store.check(ACC, T0 + 2 * MIN)?.code).toBe("PLAN_WEEKLY_LOSS");
      store.observe(ACC, 9_600, 9_600, MIDNIGHT + SEC);
      expect(store.check(ACC, MIDNIGHT + 2 * SEC)).toBeUndefined();
    });
  });

  describe("trades opened by hand in MT5", () => {
    beforeEach(() => withPlan({ dailyLossLimitPercent: 2 }));

    it("only takes stock the first time it sees an account's positions", () => {
      store.observe(ACC, 10_000, 9_700, T0 + SEC);
      expect(store.noteHandOpened(ACC, [101, 102], T0 + 2 * SEC)).toEqual([]);
      expect(store.state(ACC, T0 + 2 * SEC)?.day.breaks).toBe(0);
    });

    it("reports a new one while entries are refused, once", () => {
      store.noteHandOpened(ACC, [101], T0);
      store.observe(ACC, 10_000, 9_700, T0 + SEC);
      expect(store.noteHandOpened(ACC, [101, 205], T0 + 2 * SEC)).toEqual([205]);
      expect(store.noteHandOpened(ACC, [101, 205], T0 + 3 * SEC)).toEqual([]);
      expect(store.state(ACC, T0 + 3 * SEC)?.day.breaks).toBe(1);
    });

    it("says nothing about a new one while the plan allows entries", () => {
      store.noteHandOpened(ACC, [101], T0);
      expect(store.noteHandOpened(ACC, [101, 205], T0 + SEC)).toEqual([]);
      expect(store.state(ACC, T0 + SEC)?.day.breaks).toBe(0);
    });

    it("ignores an account without a plan", () => {
      expect(store.noteHandOpened("other", [1], T0)).toEqual([]);
      expect(store.noteHandOpened("other", [1, 2], T0 + SEC)).toEqual([]);
    });
  });

  describe("announcing state", () => {
    it("announces a lock starting, not every reading", () => {
      withPlan({ dailyLossLimitPercent: 2 });
      const seen: TradingPlanStatePayload[] = [];
      store.onStateChanged((state) => seen.push(state));
      for (let i = 1; i <= 20; i++) store.observe(ACC, 10_000, 9_990 - i, T0 + i * SEC);
      expect(seen).toEqual([]);
      store.observe(ACC, 10_000, 9_700, T0 + 30 * SEC);
      store.observe(ACC, 10_000, 9_690, T0 + 31 * SEC);
      expect(seen.map((s) => s.lock?.code)).toEqual(["PLAN_DAILY_LOSS"]);
    });

    it("announces the day rolling over", () => {
      withPlan({ maxEntriesPerDay: 5 });
      const seen: number[] = [];
      store.onStateChanged((state) => seen.push(state.day.startedAt));
      store.observe(ACC, 10_000, 10_000, MIDNIGHT + SEC);
      expect(seen).toEqual([MIDNIGHT]);
    });

    it("survives a listener that throws", () => {
      withPlan({ maxEntriesPerDay: 5 });
      store.onStateChanged(() => {
        throw new Error("listener bug");
      });
      expect(() => store.noteEntry(ACC, T0)).not.toThrow();
    });
  });

  describe("on disk", () => {
    it("saves every account and reads it back", async () => {
      withPlan({ dailyLossLimitPercent: 2, maxEntriesPerDay: 4 });
      store.noteEntry(ACC, T0);
      await store.flush();
      const saved = JSON.parse(fs.readFileSync(file, "utf8"));
      expect(saved.version).toBe(1);
      expect(Object.keys(saved.accounts)).toEqual([ACC]);

      const restarted = new TradingPlanStore(file);
      restarted.load();
      expect(restarted.size).toBe(1);
      expect(restarted.state(ACC, T0 + SEC)).toMatchObject({
        plan: { rules: { dailyLossLimitPercent: 2, maxEntriesPerDay: 4 }, commitment: true },
        day: { entries: 1, startBalance: 10_000 },
      });
    });

    it("starts empty when there is no file", () => {
      store.load();
      expect(store.size).toBe(0);
    });

    it("keeps an unreadable file aside and starts with no plans rather than crash", () => {
      fs.writeFileSync(file, "{ this is not json");
      store.load();
      expect(store.size).toBe(0);
      expect(fs.readdirSync(dir).some((name) => name.startsWith("trading-plans.json.unreadable-"))).toBe(true);
    });

    it("drops a record that does not hold together and keeps the rest", () => {
      fs.writeFileSync(
        file,
        JSON.stringify({
          version: 1,
          accounts: {
            broken: { plan: null },
            good: {
              plan: { rules: { maxEntriesPerDay: 3 }, dayOffsetMinutes: 0, commitment: true, updatedAt: 1 },
              pending: null,
              day: { index: 20773, startBalance: 500, entries: 3, refusals: 0, breaks: 0, lock: null, peakGainPercent: 0, profitArmed: false },
              week: { index: 2968, startBalance: 500, lock: null },
              orders: [],
              cooldownUntil: null,
              streakAtLastCooldown: 0,
            },
          },
        })
      );
      store.load();
      expect(store.has("broken")).toBe(false);
      expect(store.has("good")).toBe(true);
    });

    it("does not throw when the file cannot be written", async () => {
      const blocker = path.join(dir, "blocker");
      fs.writeFileSync(blocker, "a file where the folder should be");
      const blocked = new TradingPlanStore(path.join(blocker, "plans.json"));
      blocked.setPlan(ACC, plan({ maxEntriesPerDay: 2 }), T0);
      await expect(blocked.flush()).resolves.toBeUndefined();
      expect(blocked.check(ACC, T0)).toBeUndefined();
    });
  });
});
