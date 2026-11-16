import type { SetTradingPlanPayload, TradingPlanRules, TradingPlanWindow } from "../schemas/types";

/**
 * The trading plan's arithmetic, as pure functions: no clock, no disk, no
 * state. plan/tradingPlanStore.ts holds the state and calls these; keeping
 * them separate is what lets every boundary ("exactly at the limit", "one
 * minute before the window opens") be pinned by a test.
 */

const MINUTE_MS = 60_000;
const DAY_MS = 86_400_000;
const MINUTES_PER_DAY = 1440;
const MINUTES_PER_WEEK = 7 * MINUTES_PER_DAY;

/**
 * Tolerance for "reached the limit". Percentages here come out of float
 * division, and a limit of 2 must trip on a loss that prints as 2.00, not
 * wait for 2.0000000001.
 */
const EPSILON = 1e-9;

// ---------------------------------------------------------------- calendar

/** Which plan day `now` falls in. Days are counted from the epoch in the plan's own boundary. */
export function planDayIndex(now: number, dayOffsetMinutes: number): number {
  return Math.floor((now + dayOffsetMinutes * MINUTE_MS) / DAY_MS);
}

/** Epoch ms at which plan day `dayIndex` starts. */
export function planDayStart(dayIndex: number, dayOffsetMinutes: number): number {
  return dayIndex * DAY_MS - dayOffsetMinutes * MINUTE_MS;
}

/**
 * Which plan week a plan day falls in. Weeks start on Monday: day 0 of the
 * epoch was a Thursday, so the Monday before it is day -3.
 */
export function planWeekIndex(dayIndex: number): number {
  return Math.floor((dayIndex + 3) / 7);
}

/** The plan day on which plan week `weekIndex` starts (a Monday). */
export function planWeekFirstDay(weekIndex: number): number {
  return weekIndex * 7 - 3;
}

/** 0 (Sunday) to 6 (Saturday). */
function weekdayOf(dayIndex: number): number {
  return (((dayIndex + 4) % 7) + 7) % 7;
}

// ----------------------------------------------------------- trading hours

/** Why a set of windows cannot be used, or undefined when it can. */
export function invalidWindowReason(windows: TradingPlanWindow[]): string | undefined {
  for (const [i, window] of windows.entries()) {
    if (!(window.start < window.end)) {
      return `Trading-hours window ${i + 1} ends at or before it starts. A session that crosses midnight is two windows.`;
    }
  }
  return undefined;
}

export function isWithinTradingHours(windows: TradingPlanWindow[], now: number, dayOffsetMinutes: number): boolean {
  const local = now + dayOffsetMinutes * MINUTE_MS;
  const dayIndex = Math.floor(local / DAY_MS);
  const minute = Math.floor((local - dayIndex * DAY_MS) / MINUTE_MS);
  const weekday = weekdayOf(dayIndex);
  return windows.some((w) => w.days.includes(weekday) && minute >= w.start && minute < w.end);
}

/**
 * When the next window opens after `now`, or null when none does within
 * eight days (windows with no day in them cannot pass the schema, so in
 * practice there always is one).
 */
export function nextTradingWindowStart(windows: TradingPlanWindow[], now: number, dayOffsetMinutes: number): number | null {
  const today = planDayIndex(now, dayOffsetMinutes);
  let best: number | null = null;
  for (let ahead = 0; ahead <= 8; ahead++) {
    const dayIndex = today + ahead;
    const weekday = weekdayOf(dayIndex);
    for (const window of windows) {
      if (!window.days.includes(weekday)) continue;
      const startsAt = planDayStart(dayIndex, dayOffsetMinutes) + window.start * MINUTE_MS;
      if (startsAt > now && (best === null || startsAt < best)) best = startsAt;
    }
    if (best !== null) return best;
  }
  return best;
}

/** One flag per minute of the week: is a new entry allowed in it? */
function allowedMinutesOfWeek(windows: TradingPlanWindow[]): Uint8Array {
  const allowed = new Uint8Array(MINUTES_PER_WEEK);
  for (const window of windows) {
    for (const day of window.days) {
      allowed.fill(1, day * MINUTES_PER_DAY + window.start, day * MINUTES_PER_DAY + window.end);
    }
  }
  return allowed;
}

/** True when `inner` allows no minute that `outer` does not. */
function hoursWithin(inner: TradingPlanWindow[], outer: TradingPlanWindow[]): boolean {
  const a = allowedMinutesOfWeek(inner);
  const b = allowedMinutesOfWeek(outer);
  for (let i = 0; i < MINUTES_PER_WEEK; i++) {
    if (a[i] === 1 && b[i] === 0) return false;
  }
  return true;
}

// ------------------------------------------------------------ loss and gain

/**
 * How far `equity` sits below `startBalance`, as a percent of it. Negative
 * when the account is up. Null when there is no usable starting balance --
 * the caller then cannot judge the rule and lets the entry through.
 */
export function lossPercentFrom(startBalance: number | null, equity: number): number | null {
  if (startBalance === null || !(startBalance > 0) || !Number.isFinite(equity)) return null;
  return ((startBalance - equity) / startBalance) * 100;
}

export function reachedLimit(valuePercent: number, limitPercent: number): boolean {
  return valuePercent >= limitPercent - EPSILON;
}

export interface ProfitLockInput {
  rule: NonNullable<TradingPlanRules["dayProfitLock"]>;
  /** The day's gain right now, percent of the starting balance (negative when down). */
  gainPercent: number;
  /** Best gain seen so far today, BEFORE this reading. */
  peakGainPercent: number;
  /** Whether the target was already reached earlier today. */
  armed: boolean;
}

export interface ProfitLockResult {
  peakGainPercent: number;
  armed: boolean;
  /** Set when the day should lock now. */
  lockReason?: string;
}

/**
 * "Lock in a good day". Without `giveBackPercent` the day locks the moment
 * the target is reached. With it, reaching the target only arms the rule;
 * the day locks once that share of the day's best gain has been given back
 * (so a day that keeps running is left to run).
 */
export function evaluateProfitLock({ rule, gainPercent, peakGainPercent, armed }: ProfitLockInput): ProfitLockResult {
  const peak = Math.max(peakGainPercent, gainPercent);
  const nowArmed = armed || reachedLimit(gainPercent, rule.targetPercent);
  if (!nowArmed) return { peakGainPercent: peak, armed: false };

  if (rule.giveBackPercent === undefined) {
    return {
      peakGainPercent: peak,
      armed: true,
      lockReason: `Day locked in: equity reached +${fmt(peak)}% (target ${fmt(rule.targetPercent)}%). New entries are locked until the day resets.`,
    };
  }
  const floor = peak * (1 - rule.giveBackPercent / 100);
  if (gainPercent <= floor + EPSILON) {
    return {
      peakGainPercent: peak,
      armed: true,
      lockReason: `Day locked in: equity gave back ${fmt(rule.giveBackPercent)}% of today's best gain of +${fmt(peak)}%. New entries are locked until the day resets.`,
    };
  }
  return { peakGainPercent: peak, armed: true };
}

// ------------------------------------------------------------ losing streak

/** The running result of one order: every close carrying its orderId, netted. */
export interface OrderResult {
  orderId: string;
  net: number;
  lastCloseAt: number;
}

/** How many of the most recently closed orders the plan remembers per account. */
export const MAX_REMEMBERED_ORDERS = 40;

/**
 * Adds one closing deal to the per-order results. An order split into
 * tranches, or a whole grid, shares one orderId and therefore counts as ONE
 * order however many deals it closes in -- three stopped-out tranches are
 * one loss, not a streak of three.
 */
export function recordClose(orders: OrderResult[], orderId: string, net: number, at: number): OrderResult[] {
  const existing = orders.find((o) => o.orderId === orderId);
  const updated: OrderResult = existing
    ? { orderId, net: existing.net + net, lastCloseAt: Math.max(existing.lastCloseAt, at) }
    : { orderId, net, lastCloseAt: at };
  return [updated, ...orders.filter((o) => o.orderId !== orderId)]
    .sort((a, b) => b.lastCloseAt - a.lastCloseAt)
    .slice(0, MAX_REMEMBERED_ORDERS);
}

/** Losing orders in a row, counted back from the most recently closed. */
export function consecutiveLosingOrders(orders: OrderResult[]): number {
  let count = 0;
  for (const order of [...orders].sort((a, b) => b.lastCloseAt - a.lastCloseAt)) {
    if (order.net < 0) count++;
    else break;
  }
  return count;
}

// ----------------------------------------------------------- risk per order

export interface OrderRiskInput {
  volume: number;
  entryPrice: number | undefined;
  stopLoss: number;
  tickValue: number | undefined;
  tickSize: number | undefined;
  balance: number | undefined;
}

/**
 * What an order would lose at its stop, as a percent of the balance. Null
 * when any input is missing or unusable -- the rule then cannot be judged
 * and the order is let through, the same fail-open stance the other guards
 * take on missing telemetry.
 */
export function orderRiskPercent({ volume, entryPrice, stopLoss, tickValue, tickSize, balance }: OrderRiskInput): number | null {
  if (
    entryPrice === undefined ||
    tickValue === undefined ||
    tickSize === undefined ||
    balance === undefined ||
    !(tickSize > 0) ||
    !(tickValue > 0) ||
    !(balance > 0) ||
    !(volume > 0) ||
    !Number.isFinite(entryPrice) ||
    !Number.isFinite(stopLoss)
  ) {
    return null;
  }
  const riskMoney = (Math.abs(entryPrice - stopLoss) / tickSize) * tickValue * volume;
  return (riskMoney / balance) * 100;
}

// --------------------------------------------------------------- commitment

/**
 * A plan in a form two equal plans always share: windows with sorted days,
 * in a fixed order, and keys in a fixed order. Used to tell "the trader
 * asked for something looser than what applies now" from "nothing to wait
 * for".
 */
export function canonicalPlan(plan: SetTradingPlanPayload): string {
  const r = plan.rules;
  const windows = r.tradingHours?.windows
    .map((w) => ({ days: [...w.days].sort((a, b) => a - b), start: w.start, end: w.end }))
    .sort((a, b) => a.start - b.start || a.end - b.end || a.days.join().localeCompare(b.days.join()));
  return JSON.stringify({
    dailyLossLimitPercent: r.dailyLossLimitPercent ?? null,
    weeklyLossLimitPercent: r.weeklyLossLimitPercent ?? null,
    maxEntriesPerDay: r.maxEntriesPerDay ?? null,
    cooldown: r.cooldown ? { afterLosses: r.cooldown.afterLosses, minutes: r.cooldown.minutes } : null,
    tradingHours: windows ?? null,
    maxRiskPerOrderPercent: r.maxRiskPerOrderPercent ?? null,
    dayProfitLock: r.dayProfitLock
      ? { targetPercent: r.dayProfitLock.targetPercent, giveBackPercent: r.dayProfitLock.giveBackPercent ?? null }
      : null,
    dayOffsetMinutes: plan.dayOffsetMinutes,
    commitment: plan.commitment,
  });
}

/** The stricter of two "lower is stricter" limits; a missing one is the looser. */
function tighterLimit(current: number | undefined, requested: number | undefined): number | undefined {
  if (current === undefined) return requested;
  if (requested === undefined) return current;
  return Math.min(current, requested);
}

/**
 * Splits a requested plan against the one in force, under commitment.
 *
 * `now` is what applies immediately: for every rule, the stricter of what
 * is in force and what was asked. Anything the request would LOOSEN --
 * a higher limit, a removed rule, wider hours, a moved day boundary,
 * switching commitment off -- keeps its current value in `now`.
 * `deferred` is true when the request differs from `now`, i.e. some part of
 * it has to wait for the next day boundary.
 *
 * Without commitment in force the request simply applies.
 *
 * This is the piece that stops a limit being raised in the middle of a
 * loss: the moment a trader most wants to loosen a rule is the moment the
 * rule exists for.
 */
export function splitPlanChange(
  current: SetTradingPlanPayload | null,
  requested: SetTradingPlanPayload
): { now: SetTradingPlanPayload; deferred: boolean } {
  if (current === null || !current.commitment) return { now: requested, deferred: false };

  const c = current.rules;
  const r = requested.rules;
  const rules: TradingPlanRules = {};

  const daily = tighterLimit(c.dailyLossLimitPercent, r.dailyLossLimitPercent);
  if (daily !== undefined) rules.dailyLossLimitPercent = daily;
  const weekly = tighterLimit(c.weeklyLossLimitPercent, r.weeklyLossLimitPercent);
  if (weekly !== undefined) rules.weeklyLossLimitPercent = weekly;
  const entries = tighterLimit(c.maxEntriesPerDay, r.maxEntriesPerDay);
  if (entries !== undefined) rules.maxEntriesPerDay = entries;
  const risk = tighterLimit(c.maxRiskPerOrderPercent, r.maxRiskPerOrderPercent);
  if (risk !== undefined) rules.maxRiskPerOrderPercent = risk;

  // Pause after losses: sooner (fewer losses) and longer are both stricter.
  if (c.cooldown && r.cooldown) {
    rules.cooldown = {
      afterLosses: Math.min(c.cooldown.afterLosses, r.cooldown.afterLosses),
      minutes: Math.max(c.cooldown.minutes, r.cooldown.minutes),
    };
  } else if (c.cooldown ?? r.cooldown) {
    rules.cooldown = c.cooldown ?? r.cooldown;
  }

  // Trading hours: narrower applies now; anything that opens a minute the
  // current hours keep closed waits, whole.
  if (c.tradingHours && r.tradingHours) {
    rules.tradingHours = hoursWithin(r.tradingHours.windows, c.tradingHours.windows) ? r.tradingHours : c.tradingHours;
  } else if (c.tradingHours ?? r.tradingHours) {
    rules.tradingHours = c.tradingHours ?? r.tradingHours;
  }

  // Lock in a good day: a lower target locks sooner; stopping at the target
  // outright (no give-back) is the strictest form, then a smaller give-back.
  if (c.dayProfitLock && r.dayProfitLock) {
    const giveBack =
      c.dayProfitLock.giveBackPercent === undefined || r.dayProfitLock.giveBackPercent === undefined
        ? undefined
        : Math.min(c.dayProfitLock.giveBackPercent, r.dayProfitLock.giveBackPercent);
    rules.dayProfitLock = {
      targetPercent: Math.min(c.dayProfitLock.targetPercent, r.dayProfitLock.targetPercent),
      ...(giveBack === undefined ? {} : { giveBackPercent: giveBack }),
    };
  } else if (c.dayProfitLock ?? r.dayProfitLock) {
    rules.dayProfitLock = c.dayProfitLock ?? r.dayProfitLock;
  }

  const now: SetTradingPlanPayload = {
    rules,
    // Moving the day boundary could bring the reset forward, and switching
    // commitment off would undo all of the above in one tap.
    dayOffsetMinutes: current.dayOffsetMinutes,
    commitment: true,
  };
  return { now, deferred: canonicalPlan(now) !== canonicalPlan(requested) };
}

function fmt(n: number): string {
  return (Math.round(n * 100) / 100).toString();
}

export { fmt as formatPlanNumber };
