import * as fs from "node:fs";
import * as path from "node:path";
import { createLogger } from "../logger";
import type {
  SetTradingPlanPayload,
  TradingPlanRefusalCode,
  TradingPlanSettingsPayload,
  TradingPlanStatePayload,
} from "../schemas/types";
import { TRADING_PLAN_REFUSAL_CODES } from "../schemas/types";
import {
  canonicalPlan,
  consecutiveLosingOrders,
  evaluateProfitLock,
  formatPlanNumber as fmt,
  isWithinTradingHours,
  lossPercentFrom,
  nextTradingWindowStart,
  planDayIndex,
  planDayStart,
  planWeekFirstDay,
  planWeekIndex,
  reachedLimit,
  recordClose,
  splitPlanChange,
  type OrderResult,
} from "./tradingPlanGuard";

const logger = createLogger("trading-plan");

const MINUTE_MS = 60_000;
const DAY_MS = 86_400_000;
const FILE_VERSION = 1;
/** The day's best gain is written when it has risen this many percentage points, not on every reading. */
const PEAK_SAVE_STEP = 0.1;
const EPSILON = 1e-9;

interface StoredLock {
  code: TradingPlanRefusalCode;
  reason: string;
  since: number;
}

interface DayState {
  index: number;
  startBalance: number | null;
  entries: number;
  refusals: number;
  breaks: number;
  /** Latched: once set it holds until the day rolls over, whatever equity does next. */
  lock: StoredLock | null;
  peakGainPercent: number;
  profitArmed: boolean;
}

interface WeekState {
  index: number;
  startBalance: number | null;
  lock: StoredLock | null;
}

interface AccountRecord {
  plan: TradingPlanSettingsPayload | null;
  pending: (SetTradingPlanPayload & { effectiveAt: number }) | null;
  day: DayState;
  week: WeekState;
  orders: OrderResult[];
  cooldownUntil: number | null;
  /** The streak length that last started a pause. A longer streak starts another; the same one does not. */
  streakAtLastCooldown: number;
}

interface Reading {
  balance: number;
  equity: number;
}

/** What a refused entry is told. `until` is when the reason ends on its own, when the bridge can tell. */
export interface PlanRefusal {
  code: TradingPlanRefusalCode;
  reason: string;
  until: number | null;
}

type StateListener = (state: TradingPlanStatePayload) => void;

/**
 * The trader's own rules, per account, and where each account stands
 * against them.
 *
 * Kept on the bridge rather than in the app so a plan applies to every
 * paired device and survives reinstalling the app. Persisted (temp file,
 * then rename -- the same pattern as alerts/alertRuleStore.ts) so a restart
 * neither forgets a plan nor lifts a lock: the day's starting balance,
 * entry count, latched locks and the losing streak are all on disk.
 *
 * What a plan can do is narrow on purpose. `check` can REFUSE a new entry.
 * Nothing in this class can open, close or modify a position, and it is
 * only ever asked about commands that open new exposure -- closing,
 * reducing, protecting and cancelling never reach it.
 *
 * Failure stance: fail open. With no balance reading yet, or symbol data
 * the bridge does not hold, a rule that cannot be judged lets the entry
 * through, like every other pre-trade guard here on missing telemetry. The
 * locks that matter most (daily and weekly loss) are judged on every
 * ACCOUNT_INFO frame and latched, so they do not depend on data being
 * present at the instant an order arrives.
 */
export class TradingPlanStore {
  private readonly records = new Map<string, AccountRecord>();
  private readonly lastReading = new Map<string, Reading>();
  /** Hand-opened tickets seen in the last BASKET_STATUS per account. Undefined until the first one after a start. */
  private readonly knownHandTickets = new Map<string, Set<number>>();
  /** The lock last told to listeners per account, so a change in it is announced exactly once. */
  private readonly announcedLock = new Map<string, string>();
  private readonly savedPeak = new Map<string, number>();
  private readonly listeners: StateListener[] = [];
  private saving: Promise<void> = Promise.resolve();
  private saveQueued = false;

  constructor(private readonly filePath: string) {}

  /** Reads the saved plans. A missing file is a first run; an unreadable one is kept aside and reported. */
  load(): void {
    let raw: string;
    try {
      raw = fs.readFileSync(this.filePath, "utf8");
    } catch {
      return;
    }
    if (raw.trim().length === 0) return;
    try {
      const parsed = JSON.parse(raw) as { accounts?: Record<string, unknown> };
      for (const [accountId, value] of Object.entries(parsed.accounts ?? {})) {
        const record = reviveRecord(value);
        if (record) this.records.set(accountId, record);
        else logger.error("Dropped an unreadable trading plan record", { accountId });
      }
    } catch (err) {
      // Loud, and the file is kept: silently starting with no plans would
      // lift every limit the trader set.
      const aside = `${this.filePath}.unreadable-${Date.now()}`;
      try {
        fs.copyFileSync(this.filePath, aside);
      } catch {
        // best effort
      }
      logger.error("Could not read the trading plans file; starting with NO plans in force", {
        path: this.filePath,
        keptAs: aside,
        error: err instanceof Error ? err.message : String(err),
      });
    }
  }

  get size(): number {
    return this.records.size;
  }

  has(accountId: string): boolean {
    return this.records.has(accountId);
  }

  onStateChanged(listener: StateListener): void {
    this.listeners.push(listener);
  }

  /**
   * Stores the plan the trader asked for. Under commitment only the parts
   * that tighten apply now; the rest waits for the next day boundary (see
   * splitPlanChange). Returns the resulting state, which is also announced
   * to listeners.
   */
  setPlan(accountId: string, requested: SetTradingPlanPayload, now: number = Date.now()): TradingPlanStatePayload {
    let record = this.records.get(accountId);
    if (!record) {
      record = newRecord(now, requested.dayOffsetMinutes, this.lastReading.get(accountId));
      this.records.set(accountId, record);
    }
    this.advance(accountId, record, now);

    const current = record.plan ? settingsOf(record.plan) : null;
    const committedBefore = current?.commitment === true;
    const { now: effective, deferred } = splitPlanChange(current, requested);

    if (current === null || canonicalPlan(current) !== canonicalPlan(effective)) {
      record.plan = { ...effective, updatedAt: now };
    }
    record.pending = deferred
      ? { ...requested, effectiveAt: planDayStart(record.day.index + 1, effective.dayOffsetMinutes) }
      : null;

    if (!committedBefore) {
      // No commitment was in force, so the trader was free to change
      // anything: latched locks are judged afresh against the new rules,
      // and a moved day boundary takes effect now.
      record.day.lock = null;
      record.week.lock = null;
      record.day.profitArmed = false;
      this.roll(record, now, this.lastReading.get(accountId));
    }
    const reading = this.lastReading.get(accountId);
    if (reading) this.latch(accountId, record, reading.equity, now);

    logger.info("Trading plan stored", { accountId, deferred, commitment: record.plan?.commitment });
    this.scheduleSave();
    return this.announce(accountId, record, now);
  }

  /**
   * One balance/equity reading from the EA. Called on every ACCOUNT_INFO
   * frame, so it does nothing at all for an account without a plan beyond
   * remembering the reading, and for one with a plan it only compares a
   * few numbers.
   */
  observe(accountId: string, balance: number, equity: number, now: number = Date.now()): void {
    if (!Number.isFinite(balance) || !Number.isFinite(equity)) return;
    const reading = this.lastReading.get(accountId);
    if (reading) {
      reading.balance = balance;
      reading.equity = equity;
    } else {
      this.lastReading.set(accountId, { balance, equity });
    }

    const record = this.records.get(accountId);
    if (!record) return;
    const changed = this.advance(accountId, record, now);
    const lock = this.standingLock(record, now);
    if (changed) this.scheduleSave();
    if (changed || lockKey(lock) !== this.announcedLock.get(accountId)) this.announce(accountId, record, now);
  }

  /**
   * Whether a new entry on this account must be refused, and why. `order`
   * is given for an EXECUTE_ORDER only, with the share of the balance it
   * would lose at its stop (null when that could not be worked out).
   *
   * A refusal is counted against the day -- it is the plan doing its job,
   * and the review screen reports how often it had to.
   */
  check(accountId: string, now: number = Date.now(), order?: { riskPercent: number | null }): PlanRefusal | undefined {
    const record = this.records.get(accountId);
    if (!record?.plan) return undefined;
    if (this.advance(accountId, record, now)) this.scheduleSave();

    let refusal: PlanRefusal | null = this.standingLock(record, now);
    const riskLimit = record.plan.rules.maxRiskPerOrderPercent;
    if (
      !refusal &&
      order &&
      riskLimit !== undefined &&
      order.riskPercent !== null &&
      order.riskPercent > riskLimit + EPSILON
    ) {
      refusal = {
        code: "PLAN_RISK_PER_ORDER",
        reason: `This order would risk ${fmt(order.riskPercent)}% of the balance at its stop; your plan allows ${fmt(riskLimit)}% per order.`,
        until: null,
      };
    }
    if (!refusal) return undefined;

    record.day.refusals++;
    this.scheduleSave();
    this.announce(accountId, record, now);
    return refusal;
  }

  /** One entry reached a terminal. Counted against the day's entry limit. */
  noteEntry(accountId: string, now: number = Date.now()): void {
    const record = this.records.get(accountId);
    if (!record?.plan) return;
    this.advance(accountId, record, now);
    record.day.entries++;
    this.scheduleSave();
    this.announce(accountId, record, now);
  }

  /** One closing deal the EA reported. Feeds the pause-after-losses rule. */
  noteClose(accountId: string, orderId: string, net: number, now: number = Date.now()): void {
    const record = this.records.get(accountId);
    if (!record?.plan || orderId.length === 0 || !Number.isFinite(net)) return;
    this.advance(accountId, record, now);

    record.orders = recordClose(record.orders, orderId, net, now);
    const streak = consecutiveLosingOrders(record.orders);
    if (streak < record.streakAtLastCooldown) record.streakAtLastCooldown = streak;
    const rule = record.plan.rules.cooldown;
    if (rule && streak >= rule.afterLosses && streak > record.streakAtLastCooldown) {
      record.cooldownUntil = now + rule.minutes * MINUTE_MS;
      record.streakAtLastCooldown = streak;
      logger.info("Trading plan: pause after losses started", { accountId, streak, minutes: rule.minutes });
    }
    this.scheduleSave();
    this.announce(accountId, record, now);
  }

  /**
   * The hand-opened positions an account currently holds. Returns the
   * tickets that are NEW since the last call while the plan is refusing
   * entries -- trades the trader placed in MT5 itself, which the bridge
   * cannot refuse and so records as a breach instead.
   *
   * The first call after a start only takes stock: a position that was
   * already open is not a breach of anything.
   */
  noteHandOpened(accountId: string, tickets: number[], now: number = Date.now()): number[] {
    const record = this.records.get(accountId);
    if (!record) return [];
    const known = this.knownHandTickets.get(accountId);
    this.knownHandTickets.set(accountId, new Set(tickets));
    if (!known || !record.plan) return [];

    const fresh = tickets.filter((ticket) => !known.has(ticket));
    if (fresh.length === 0) return [];
    this.advance(accountId, record, now);
    if (!this.standingLock(record, now)) return [];

    record.day.breaks += fresh.length;
    this.scheduleSave();
    this.announce(accountId, record, now);
    return fresh;
  }

  /** Where one account stands. Undefined when it has no plan record. */
  state(accountId: string, now: number = Date.now()): TradingPlanStatePayload | undefined {
    const record = this.records.get(accountId);
    if (!record) return undefined;
    if (this.advance(accountId, record, now)) this.scheduleSave();
    return this.buildState(accountId, record, now);
  }

  states(now: number = Date.now()): TradingPlanStatePayload[] {
    return [...this.records.keys()].map((accountId) => this.state(accountId, now)!);
  }

  /** Waits for any queued save. For shutdown and tests. */
  async flush(): Promise<void> {
    await this.saving;
  }

  // ------------------------------------------------------------- internals

  /**
   * Brings a record up to `now`: applies a waiting change that has come
   * due, rolls the day and week over, and latches any limit the latest
   * reading has reached. Returns whether anything worth saving changed.
   */
  private advance(accountId: string, record: AccountRecord, now: number): boolean {
    let changed = false;

    if (record.pending && now >= record.pending.effectiveAt) {
      const previous = record.plan;
      const { effectiveAt: _effectiveAt, ...settings } = record.pending;
      record.plan = { ...settings, updatedAt: now };
      record.pending = null;
      // The weekly latch outlives the day. If the change that just came due
      // raised or removed the weekly limit, judge the week again rather
      // than hold a lock the plan no longer asks for.
      const before = previous?.rules.weeklyLossLimitPercent;
      const after = record.plan.rules.weeklyLossLimitPercent;
      if (after === undefined || (before !== undefined && after > before)) record.week.lock = null;
      if (!record.plan.rules.cooldown) record.cooldownUntil = null;
      logger.info("Trading plan: waiting change is now in force", { accountId });
      changed = true;
    }

    const reading = this.lastReading.get(accountId);
    if (this.roll(record, now, reading)) changed = true;
    if (reading && this.latch(accountId, record, reading.equity, now)) changed = true;
    return changed;
  }

  private roll(record: AccountRecord, now: number, reading: Reading | undefined): boolean {
    const offset = record.plan?.dayOffsetMinutes ?? 0;
    const dayIndex = planDayIndex(now, offset);
    const weekIndex = planWeekIndex(dayIndex);
    let changed = false;

    if (record.day.index !== dayIndex) {
      record.day = newDay(dayIndex, reading);
      changed = true;
    } else if (record.day.startBalance === null && reading) {
      record.day.startBalance = reading.balance;
      changed = true;
    }
    if (record.week.index !== weekIndex) {
      record.week = { index: weekIndex, startBalance: reading?.balance ?? null, lock: null };
      changed = true;
    } else if (record.week.startBalance === null && reading) {
      record.week.startBalance = reading.balance;
      changed = true;
    }
    return changed;
  }

  /** Sets the latched locks the latest equity has earned. Never clears one. */
  private latch(accountId: string, record: AccountRecord, equity: number, now: number): boolean {
    const rules = record.plan?.rules;
    if (!rules) return false;
    let changed = false;

    const dayLoss = lossPercentFrom(record.day.startBalance, equity);
    if (!record.day.lock && rules.dailyLossLimitPercent !== undefined && dayLoss !== null) {
      if (reachedLimit(dayLoss, rules.dailyLossLimitPercent)) {
        record.day.lock = {
          code: "PLAN_DAILY_LOSS",
          reason: `Daily loss limit reached: equity fell ${fmt(dayLoss)}% below today's starting balance (limit ${fmt(rules.dailyLossLimitPercent)}%). New entries are locked until the day resets.`,
          since: now,
        };
        logger.warn("Trading plan: daily loss limit reached, entries locked", { accountId, lossPercent: dayLoss });
        changed = true;
      }
    }

    if (!record.day.lock && rules.dayProfitLock && dayLoss !== null) {
      const result = evaluateProfitLock({
        rule: rules.dayProfitLock,
        gainPercent: -dayLoss,
        peakGainPercent: record.day.peakGainPercent,
        armed: record.day.profitArmed,
      });
      if (result.armed !== record.day.profitArmed) changed = true;
      record.day.profitArmed = result.armed;
      record.day.peakGainPercent = result.peakGainPercent;
      if (result.peakGainPercent - (this.savedPeak.get(accountId) ?? 0) >= PEAK_SAVE_STEP) {
        this.savedPeak.set(accountId, result.peakGainPercent);
        changed = true;
      }
      if (result.lockReason) {
        record.day.lock = { code: "PLAN_DAY_LOCKED_IN", reason: result.lockReason, since: now };
        logger.info("Trading plan: day locked in", { accountId, gainPercent: -dayLoss });
        changed = true;
      }
    }

    const weekLoss = lossPercentFrom(record.week.startBalance, equity);
    if (!record.week.lock && rules.weeklyLossLimitPercent !== undefined && weekLoss !== null) {
      if (reachedLimit(weekLoss, rules.weeklyLossLimitPercent)) {
        record.week.lock = {
          code: "PLAN_WEEKLY_LOSS",
          reason: `Weekly loss limit reached: equity fell ${fmt(weekLoss)}% below this week's starting balance (limit ${fmt(rules.weeklyLossLimitPercent)}%). New entries are locked until the week resets.`,
          since: now,
        };
        logger.warn("Trading plan: weekly loss limit reached, entries locked", { accountId, lossPercent: weekLoss });
        changed = true;
      }
    }
    return changed;
  }

  /** The reason a new entry would be refused right now, whatever the order is. */
  private standingLock(record: AccountRecord, now: number): PlanRefusal | null {
    const plan = record.plan;
    if (!plan) return null;
    const offset = plan.dayOffsetMinutes;
    const dayEnd = planDayStart(record.day.index + 1, offset);

    if (record.week.lock) {
      const weekEnd = planDayStart(planWeekFirstDay(record.week.index + 1), offset);
      return { code: record.week.lock.code, reason: record.week.lock.reason, until: weekEnd };
    }
    if (record.day.lock) {
      return { code: record.day.lock.code, reason: record.day.lock.reason, until: dayEnd };
    }
    const hours = plan.rules.tradingHours;
    if (hours && !isWithinTradingHours(hours.windows, now, offset)) {
      return {
        code: "PLAN_OUTSIDE_HOURS",
        reason: "Outside the trading hours in your plan. New entries are refused until the next window opens.",
        until: nextTradingWindowStart(hours.windows, now, offset),
      };
    }
    const cooldown = plan.rules.cooldown;
    if (cooldown && record.cooldownUntil !== null && now < record.cooldownUntil) {
      const streak = consecutiveLosingOrders(record.orders);
      return {
        code: "PLAN_COOLDOWN",
        reason: `Pause after ${streak} losing order${streak === 1 ? "" : "s"} in a row. New entries are allowed again when the pause ends.`,
        until: record.cooldownUntil,
      };
    }
    const maxEntries = plan.rules.maxEntriesPerDay;
    if (maxEntries !== undefined && record.day.entries >= maxEntries) {
      return {
        code: "PLAN_MAX_ENTRIES",
        reason: `Entry limit reached: ${record.day.entries} of ${maxEntries} entries today. New entries are locked until the day resets.`,
        until: dayEnd,
      };
    }
    return null;
  }

  private buildState(accountId: string, record: AccountRecord, now: number): TradingPlanStatePayload {
    const offset = record.plan?.dayOffsetMinutes ?? 0;
    const dayStart = planDayStart(record.day.index, offset);
    const weekStart = planDayStart(planWeekFirstDay(record.week.index), offset);
    return {
      accountId,
      plan: record.plan,
      pending: record.pending,
      day: {
        startedAt: dayStart,
        endsAt: dayStart + DAY_MS,
        startBalance: record.day.startBalance,
        entries: record.day.entries,
        refusals: record.day.refusals,
        breaks: record.day.breaks,
        peakGainPercent: Math.round(record.day.peakGainPercent * 100) / 100,
      },
      week: { startedAt: weekStart, endsAt: weekStart + 7 * DAY_MS, startBalance: record.week.startBalance },
      lock: this.standingLock(record, now),
      consecutiveLosses: consecutiveLosingOrders(record.orders),
      asOf: now,
    };
  }

  private announce(accountId: string, record: AccountRecord, now: number): TradingPlanStatePayload {
    const state = this.buildState(accountId, record, now);
    this.announcedLock.set(accountId, lockKey(state.lock));
    for (const listener of this.listeners) {
      try {
        listener(state);
      } catch (err) {
        logger.error("A trading plan listener failed", { error: err instanceof Error ? err.message : String(err) });
      }
    }
    return state;
  }

  /**
   * Queues one write of the whole file. Coalesced: however many changes
   * land before the disk is free, the next write carries all of them.
   * Asynchronous because `check` and `noteEntry` run on the order path.
   */
  private scheduleSave(): void {
    if (this.saveQueued) return;
    this.saveQueued = true;
    this.saving = this.saving.then(async () => {
      this.saveQueued = false;
      try {
        const body = JSON.stringify({ version: FILE_VERSION, accounts: Object.fromEntries(this.records) }, null, 2);
        const tmp = `${this.filePath}.tmp`;
        await fs.promises.mkdir(path.dirname(this.filePath), { recursive: true });
        await fs.promises.writeFile(tmp, body);
        await fs.promises.rename(tmp, this.filePath);
      } catch (err) {
        logger.error("Could not save trading plans", {
          path: this.filePath,
          error: err instanceof Error ? err.message : String(err),
        });
      }
    });
  }
}

function lockKey(lock: PlanRefusal | null): string {
  return lock ? `${lock.code}:${lock.until ?? ""}` : "";
}

function settingsOf(plan: TradingPlanSettingsPayload): SetTradingPlanPayload {
  return { rules: plan.rules, dayOffsetMinutes: plan.dayOffsetMinutes, commitment: plan.commitment };
}

function newDay(index: number, reading: Reading | undefined): DayState {
  return {
    index,
    startBalance: reading?.balance ?? null,
    entries: 0,
    refusals: 0,
    breaks: 0,
    lock: null,
    peakGainPercent: 0,
    profitArmed: false,
  };
}

function newRecord(now: number, dayOffsetMinutes: number, reading: Reading | undefined): AccountRecord {
  const dayIndex = planDayIndex(now, dayOffsetMinutes);
  return {
    plan: null,
    pending: null,
    day: newDay(dayIndex, reading),
    week: { index: planWeekIndex(dayIndex), startBalance: reading?.balance ?? null, lock: null },
    orders: [],
    cooldownUntil: null,
    streakAtLastCooldown: 0,
  };
}

// ------------------------------------------------------------------ revive
//
// The file is written by this class, but it is also a file on a VPS that a
// person can open. Everything read back is checked, and a record that does
// not hold together is dropped (and logged) rather than trusted.

function reviveRecord(value: unknown): AccountRecord | undefined {
  if (!isObject(value)) return undefined;
  const day = isObject(value.day) ? value.day : undefined;
  const week = isObject(value.week) ? value.week : undefined;
  if (!day || !week || !isFiniteNumber(day.index) || !isFiniteNumber(week.index)) return undefined;

  const plan = revivePlan(value.plan);
  const pending = revivePlan(value.pending);
  const pendingAt = isObject(value.pending) ? value.pending.effectiveAt : undefined;

  return {
    plan: plan ? { ...plan, updatedAt: isObject(value.plan) && isFiniteNumber(value.plan.updatedAt) ? value.plan.updatedAt : 0 } : null,
    pending: pending && isFiniteNumber(pendingAt) ? { ...pending, effectiveAt: pendingAt } : null,
    day: {
      index: day.index,
      startBalance: nullableNumber(day.startBalance),
      entries: countOf(day.entries),
      refusals: countOf(day.refusals),
      breaks: countOf(day.breaks),
      lock: reviveLock(day.lock),
      peakGainPercent: isFiniteNumber(day.peakGainPercent) ? day.peakGainPercent : 0,
      profitArmed: day.profitArmed === true,
    },
    week: { index: week.index, startBalance: nullableNumber(week.startBalance), lock: reviveLock(week.lock) },
    orders: Array.isArray(value.orders)
      ? value.orders.filter(
          (o): o is OrderResult =>
            isObject(o) && typeof o.orderId === "string" && isFiniteNumber(o.net) && isFiniteNumber(o.lastCloseAt)
        )
      : [],
    cooldownUntil: nullableNumber(value.cooldownUntil),
    streakAtLastCooldown: countOf(value.streakAtLastCooldown),
  };
}

function revivePlan(value: unknown): SetTradingPlanPayload | undefined {
  if (!isObject(value) || !isObject(value.rules)) return undefined;
  if (!isFiniteNumber(value.dayOffsetMinutes) || typeof value.commitment !== "boolean") return undefined;
  return {
    rules: value.rules as SetTradingPlanPayload["rules"],
    dayOffsetMinutes: value.dayOffsetMinutes,
    commitment: value.commitment,
  };
}

function reviveLock(value: unknown): StoredLock | null {
  if (!isObject(value) || typeof value.reason !== "string" || !isFiniteNumber(value.since)) return null;
  const code = TRADING_PLAN_REFUSAL_CODES.find((c) => c === value.code);
  return code ? { code, reason: value.reason, since: value.since } : null;
}

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isFiniteNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

function nullableNumber(value: unknown): number | null {
  return isFiniteNumber(value) ? value : null;
}

function countOf(value: unknown): number {
  return isFiniteNumber(value) && value >= 0 ? Math.floor(value) : 0;
}
