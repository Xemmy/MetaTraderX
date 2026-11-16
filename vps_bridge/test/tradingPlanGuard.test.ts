import { describe, expect, it } from "vitest";
import {
  canonicalPlan,
  consecutiveLosingOrders,
  evaluateProfitLock,
  invalidWindowReason,
  isWithinTradingHours,
  lossPercentFrom,
  nextTradingWindowStart,
  orderRiskPercent,
  planDayIndex,
  planDayStart,
  planWeekFirstDay,
  planWeekIndex,
  reachedLimit,
  recordClose,
  splitPlanChange,
  MAX_REMEMBERED_ORDERS,
  type OrderResult,
} from "../src/plan/tradingPlanGuard";
import type { SetTradingPlanPayload, TradingPlanRules } from "../src/schemas/types";

const MIN = 60_000;
const HOUR = 60 * MIN;
/** Monday 2026-11-16 10:00 UTC. */
const MONDAY_10 = Date.UTC(2026, 10, 16, 10, 0, 0);

function plan(rules: TradingPlanRules, extra: Partial<SetTradingPlanPayload> = {}): SetTradingPlanPayload {
  return { rules, dayOffsetMinutes: 0, commitment: true, ...extra };
}

describe("plan calendar", () => {
  it("starts a day at UTC midnight by default", () => {
    const index = planDayIndex(MONDAY_10, 0);
    expect(planDayStart(index, 0)).toBe(Date.UTC(2026, 10, 16));
    expect(planDayIndex(Date.UTC(2026, 10, 16, 23, 59, 59), 0)).toBe(index);
    expect(planDayIndex(Date.UTC(2026, 10, 17, 0, 0, 0), 0)).toBe(index + 1);
  });

  it("moves the boundary east and west of UTC", () => {
    // UTC+2: the day starts at 22:00 UTC the evening before.
    const east = planDayIndex(Date.UTC(2026, 10, 16, 22, 0, 0), 120);
    expect(planDayStart(east, 120)).toBe(Date.UTC(2026, 10, 16, 22, 0, 0));
    expect(planDayIndex(Date.UTC(2026, 10, 16, 21, 59, 59), 120)).toBe(east - 1);
    // UTC-5: the day starts at 05:00 UTC.
    const west = planDayIndex(Date.UTC(2026, 10, 16, 5, 0, 0), -300);
    expect(planDayStart(west, -300)).toBe(Date.UTC(2026, 10, 16, 5, 0, 0));
    expect(planDayIndex(Date.UTC(2026, 10, 16, 4, 59, 59), -300)).toBe(west - 1);
  });

  it("starts a week on Monday", () => {
    const monday = planDayIndex(MONDAY_10, 0);
    const week = planWeekIndex(monday);
    expect(planWeekFirstDay(week)).toBe(monday);
    expect(planWeekIndex(monday - 1)).toBe(week - 1); // Sunday belongs to the week before
    expect(planWeekIndex(monday + 6)).toBe(week); //     the next Sunday still belongs to it
    expect(planWeekIndex(monday + 7)).toBe(week + 1);
  });
});

describe("trading hours", () => {
  const weekdays = [{ days: [1, 2, 3, 4, 5], start: 8 * 60, end: 17 * 60 }];

  it("is open from the start minute, inclusive, to the end minute, exclusive", () => {
    const day = Date.UTC(2026, 10, 16);
    expect(isWithinTradingHours(weekdays, day + 8 * HOUR - 1, 0)).toBe(false);
    expect(isWithinTradingHours(weekdays, day + 8 * HOUR, 0)).toBe(true);
    expect(isWithinTradingHours(weekdays, day + 17 * HOUR - 1, 0)).toBe(true);
    expect(isWithinTradingHours(weekdays, day + 17 * HOUR, 0)).toBe(false);
  });

  it("is closed on a day no window names", () => {
    const sunday = Date.UTC(2026, 10, 15, 10, 0, 0);
    expect(isWithinTradingHours(weekdays, sunday, 0)).toBe(false);
  });

  it("reads the weekday and minute in the plan's own boundary", () => {
    // Sunday 23:00 UTC is Monday 09:00 at UTC+10.
    expect(isWithinTradingHours(weekdays, Date.UTC(2026, 10, 15, 23, 0, 0), 600)).toBe(true);
  });

  it("finds when the next window opens, today or days ahead", () => {
    const day = Date.UTC(2026, 10, 16);
    expect(nextTradingWindowStart(weekdays, day + 6 * HOUR, 0)).toBe(day + 8 * HOUR);
    // Monday evening: tomorrow 08:00.
    expect(nextTradingWindowStart(weekdays, day + 20 * HOUR, 0)).toBe(day + 32 * HOUR);
    // Friday evening: Monday 08:00.
    const friday = Date.UTC(2026, 10, 20);
    expect(nextTradingWindowStart(weekdays, friday + 20 * HOUR, 0)).toBe(Date.UTC(2026, 10, 23, 8, 0, 0));
  });

  it("rejects a window that ends at or before it starts", () => {
    expect(invalidWindowReason(weekdays)).toBeUndefined();
    expect(invalidWindowReason([{ days: [1], start: 600, end: 600 }])).toMatch(/window 1/);
    expect(invalidWindowReason([...weekdays, { days: [1], start: 1320, end: 120 }])).toMatch(/window 2/);
  });
});

describe("loss and limit", () => {
  it("is the fall below the starting balance as a percent of it", () => {
    expect(lossPercentFrom(10_000, 9_800)).toBeCloseTo(2);
    expect(lossPercentFrom(10_000, 10_300)).toBeCloseTo(-3);
  });

  it("cannot be judged without a usable starting balance", () => {
    expect(lossPercentFrom(null, 9_800)).toBeNull();
    expect(lossPercentFrom(0, 9_800)).toBeNull();
    expect(lossPercentFrom(10_000, Number.NaN)).toBeNull();
  });

  it("is reached exactly at the limit, not only past it", () => {
    expect(reachedLimit(1.99, 2)).toBe(false);
    expect(reachedLimit(2, 2)).toBe(true);
    expect(reachedLimit(lossPercentFrom(10_000, 9_800)!, 2)).toBe(true);
    expect(reachedLimit(2.01, 2)).toBe(true);
  });
});

describe("lock in a good day", () => {
  it("does nothing below the target", () => {
    expect(evaluateProfitLock({ rule: { targetPercent: 3 }, gainPercent: 2.9, peakGainPercent: 1, armed: false })).toEqual({
      peakGainPercent: 2.9,
      armed: false,
    });
  });

  it("locks at the target when there is no give-back", () => {
    const result = evaluateProfitLock({ rule: { targetPercent: 3 }, gainPercent: 3, peakGainPercent: 2, armed: false });
    expect(result.armed).toBe(true);
    expect(result.lockReason).toMatch(/reached \+3%/);
  });

  it("with a give-back, only arms at the target and lets the day run", () => {
    const rule = { targetPercent: 3, giveBackPercent: 50 };
    const armed = evaluateProfitLock({ rule, gainPercent: 4, peakGainPercent: 0, armed: false });
    expect(armed).toEqual({ peakGainPercent: 4, armed: true });
    const running = evaluateProfitLock({ rule, gainPercent: 6, peakGainPercent: 4, armed: true });
    expect(running).toEqual({ peakGainPercent: 6, armed: true });
  });

  it("locks once the share of the best gain has been given back, exactly at it", () => {
    const rule = { targetPercent: 3, giveBackPercent: 50 };
    const above = evaluateProfitLock({ rule, gainPercent: 3.01, peakGainPercent: 6, armed: true });
    expect(above.lockReason).toBeUndefined();
    const at = evaluateProfitLock({ rule, gainPercent: 3, peakGainPercent: 6, armed: true });
    expect(at.lockReason).toMatch(/gave back 50%/);
  });

  it("stays armed after falling back under the target", () => {
    const rule = { targetPercent: 3, giveBackPercent: 50 };
    const result = evaluateProfitLock({ rule, gainPercent: 2.5, peakGainPercent: 4, armed: true });
    expect(result.armed).toBe(true);
    expect(result.lockReason).toBeUndefined(); // 2.5 is still above half of 4
  });
});

describe("losing streak", () => {
  it("counts an order's closes as one order", () => {
    let orders: OrderResult[] = [];
    orders = recordClose(orders, "A", -10, 1);
    orders = recordClose(orders, "A", -5, 2);
    orders = recordClose(orders, "A", -5, 3);
    expect(orders).toEqual([{ orderId: "A", net: -20, lastCloseAt: 3 }]);
    expect(consecutiveLosingOrders(orders)).toBe(1);
  });

  it("nets an order: a winning tranche can outweigh losing ones", () => {
    let orders: OrderResult[] = [];
    orders = recordClose(orders, "A", 30, 1);
    orders = recordClose(orders, "A", -10, 2);
    expect(consecutiveLosingOrders(orders)).toBe(0);
  });

  it("counts back from the most recently closed order and stops at a winner", () => {
    let orders: OrderResult[] = [];
    orders = recordClose(orders, "A", -10, 1);
    orders = recordClose(orders, "B", 5, 2);
    orders = recordClose(orders, "C", -10, 3);
    orders = recordClose(orders, "D", -10, 4);
    expect(consecutiveLosingOrders(orders)).toBe(2);
  });

  it("treats a breakeven order as ending the streak", () => {
    let orders: OrderResult[] = [];
    orders = recordClose(orders, "A", -10, 1);
    orders = recordClose(orders, "B", 0, 2);
    expect(consecutiveLosingOrders(orders)).toBe(0);
  });

  it("remembers a bounded number of orders", () => {
    let orders: OrderResult[] = [];
    for (let i = 0; i < MAX_REMEMBERED_ORDERS + 10; i++) orders = recordClose(orders, `o${i}`, -1, i);
    expect(orders).toHaveLength(MAX_REMEMBERED_ORDERS);
    expect(orders[0].orderId).toBe(`o${MAX_REMEMBERED_ORDERS + 9}`);
  });
});

describe("risk per order", () => {
  const base = { volume: 0.5, entryPrice: 1.1, stopLoss: 1.098, tickValue: 1, tickSize: 0.00001, balance: 10_000 };

  it("is lots x stop distance in ticks x tick value, as a percent of the balance", () => {
    // 200 ticks x 1.00 x 0.5 lots = 100 = 1% of 10,000.
    expect(orderRiskPercent(base)).toBeCloseTo(1);
  });

  it("is the same for a sell with the stop above", () => {
    expect(orderRiskPercent({ ...base, entryPrice: 1.098, stopLoss: 1.1 })).toBeCloseTo(1);
  });

  it("cannot be judged when a figure is missing or unusable", () => {
    expect(orderRiskPercent({ ...base, entryPrice: undefined })).toBeNull();
    expect(orderRiskPercent({ ...base, tickValue: undefined })).toBeNull();
    expect(orderRiskPercent({ ...base, tickSize: 0 })).toBeNull();
    expect(orderRiskPercent({ ...base, balance: undefined })).toBeNull();
    expect(orderRiskPercent({ ...base, balance: 0 })).toBeNull();
  });
});

describe("commitment: what applies now and what waits", () => {
  it("applies anything at once when no plan is in force", () => {
    const requested = plan({ dailyLossLimitPercent: 2 });
    expect(splitPlanChange(null, requested)).toEqual({ now: requested, deferred: false });
  });

  it("applies anything at once when the plan in force has no commitment", () => {
    const current = plan({ dailyLossLimitPercent: 2 }, { commitment: false });
    const requested = plan({ dailyLossLimitPercent: 10 }, { commitment: false });
    expect(splitPlanChange(current, requested)).toEqual({ now: requested, deferred: false });
  });

  it("applies a tighter limit at once", () => {
    const result = splitPlanChange(plan({ dailyLossLimitPercent: 3 }), plan({ dailyLossLimitPercent: 2 }));
    expect(result.now.rules.dailyLossLimitPercent).toBe(2);
    expect(result.deferred).toBe(false);
  });

  it("makes a looser limit wait and keeps the current one", () => {
    const result = splitPlanChange(plan({ dailyLossLimitPercent: 2 }), plan({ dailyLossLimitPercent: 5 }));
    expect(result.now.rules.dailyLossLimitPercent).toBe(2);
    expect(result.deferred).toBe(true);
  });

  it("makes removing a rule wait", () => {
    const result = splitPlanChange(plan({ dailyLossLimitPercent: 2, maxEntriesPerDay: 5 }), plan({ maxEntriesPerDay: 5 }));
    expect(result.now.rules).toEqual({ dailyLossLimitPercent: 2, maxEntriesPerDay: 5 });
    expect(result.deferred).toBe(true);
  });

  it("applies a newly added rule at once", () => {
    const result = splitPlanChange(plan({ dailyLossLimitPercent: 2 }), plan({ dailyLossLimitPercent: 2, maxEntriesPerDay: 4 }));
    expect(result.now.rules).toEqual({ dailyLossLimitPercent: 2, maxEntriesPerDay: 4 });
    expect(result.deferred).toBe(false);
  });

  it("splits a mixed request: the tighter part now, the looser part later", () => {
    const result = splitPlanChange(
      plan({ dailyLossLimitPercent: 2, maxEntriesPerDay: 5 }),
      plan({ dailyLossLimitPercent: 4, maxEntriesPerDay: 3 })
    );
    expect(result.now.rules).toEqual({ dailyLossLimitPercent: 2, maxEntriesPerDay: 3 });
    expect(result.deferred).toBe(true);
  });

  it("treats a pause as tighter when it starts sooner or lasts longer", () => {
    const current = plan({ cooldown: { afterLosses: 3, minutes: 30 } });
    expect(splitPlanChange(current, plan({ cooldown: { afterLosses: 2, minutes: 60 } }))).toMatchObject({
      now: { rules: { cooldown: { afterLosses: 2, minutes: 60 } } },
      deferred: false,
    });
    // Sooner but shorter: the sooner part applies, the shorter part waits.
    expect(splitPlanChange(current, plan({ cooldown: { afterLosses: 2, minutes: 10 } }))).toMatchObject({
      now: { rules: { cooldown: { afterLosses: 2, minutes: 30 } } },
      deferred: true,
    });
  });

  it("applies narrower hours at once and makes wider hours wait", () => {
    const wide = { windows: [{ days: [1, 2, 3, 4, 5], start: 480, end: 1020 }] };
    const narrow = { windows: [{ days: [1, 2, 3], start: 540, end: 960 }] };
    expect(splitPlanChange(plan({ tradingHours: wide }), plan({ tradingHours: narrow }))).toMatchObject({
      now: { rules: { tradingHours: narrow } },
      deferred: false,
    });
    expect(splitPlanChange(plan({ tradingHours: narrow }), plan({ tradingHours: wide }))).toMatchObject({
      now: { rules: { tradingHours: narrow } },
      deferred: true,
    });
  });

  it("sees the same hours written two ways as no change", () => {
    const a = { windows: [{ days: [1, 2], start: 480, end: 1020 }] };
    const b = { windows: [{ days: [2], start: 480, end: 1020 }, { days: [1], start: 480, end: 1020 }] };
    const result = splitPlanChange(plan({ tradingHours: a }), plan({ tradingHours: b }));
    expect(result.now.rules.tradingHours).toEqual(b);
    // Same allowed minutes, different spelling: nothing loosened, and what
    // applies now is exactly what was asked.
    expect(result.deferred).toBe(false);
  });

  it("treats stopping at the target as stricter than any give-back", () => {
    const strict = plan({ dayProfitLock: { targetPercent: 3 } });
    const lenient = plan({ dayProfitLock: { targetPercent: 3, giveBackPercent: 50 } });
    expect(splitPlanChange(lenient, strict)).toMatchObject({ now: { rules: { dayProfitLock: { targetPercent: 3 } } }, deferred: false });
    const loosened = splitPlanChange(strict, lenient);
    expect(loosened.now.rules.dayProfitLock).toEqual({ targetPercent: 3 });
    expect(loosened.deferred).toBe(true);
  });

  it("makes moving the day boundary wait", () => {
    const result = splitPlanChange(plan({ dailyLossLimitPercent: 2 }), plan({ dailyLossLimitPercent: 2 }, { dayOffsetMinutes: 120 }));
    expect(result.now.dayOffsetMinutes).toBe(0);
    expect(result.deferred).toBe(true);
  });

  it("makes switching commitment off wait", () => {
    const result = splitPlanChange(plan({ dailyLossLimitPercent: 2 }), plan({ dailyLossLimitPercent: 2 }, { commitment: false }));
    expect(result.now.commitment).toBe(true);
    expect(result.deferred).toBe(true);
  });

  it("sees a repeat of the plan in force as nothing to wait for", () => {
    const current = plan({ dailyLossLimitPercent: 2, cooldown: { afterLosses: 2, minutes: 30 } });
    expect(splitPlanChange(current, structuredClone(current)).deferred).toBe(false);
  });

  it("canonicalPlan ignores the order of days and windows", () => {
    const a = plan({ tradingHours: { windows: [{ days: [5, 1], start: 60, end: 120 }, { days: [2], start: 0, end: 30 }] } });
    const b = plan({ tradingHours: { windows: [{ days: [2], start: 0, end: 30 }, { days: [1, 5], start: 60, end: 120 }] } });
    expect(canonicalPlan(a)).toBe(canonicalPlan(b));
  });
});
