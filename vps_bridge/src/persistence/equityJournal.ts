import { promises as fsp } from "node:fs";
import * as path from "node:path";
import { config } from "../config";
import { createLogger } from "../logger";
import { EQUITY_HISTORY_MAX_POINTS, EQUITY_HISTORY_MIN_POINTS } from "../schemas/getEquityHistory.schema";
import type {
  EquityDrawdownPayload,
  EquityHistoryDayPayload,
  EquityHistoryPointPayload,
  EquityHistorySummaryPayload,
} from "../schemas/types";

const logger = createLogger("equity-journal");

const DAY_MS = 86_400_000;
const DEFAULT_MAX_POINTS = 400;
/** About four years of day rows -- bounds the reply, not the storage. */
const MAX_DAYS = 1500;
/** A failing disk would otherwise log once per account per interval, forever. */
const WRITE_ERROR_LOG_INTERVAL_MS = 60_000;

/**
 * One sample as stored: the account at the end of one interval. Short keys
 * on purpose -- this file gains a line per account per interval for as long
 * as the bridge runs.
 *
 * `h`/`l` are the equity extremes inside the interval. `hf` is written as 1
 * only when the high came BEFORE the low. Without it a drawdown inside one
 * interval is ambiguous: 100 -> 105 -> 90 fell 15 from its peak, while
 * 100 -> 90 -> 105 fell 10, and both store h=105, l=90.
 */
interface StoredRow {
  t: number;
  b: number;
  e: number;
  h: number;
  l: number;
  hf?: 1;
}

interface OpenBucket {
  t: number;
  b: number;
  e: number;
  h: number;
  l: number;
  highAt: number;
  lowAt: number;
}

export interface EquityJournalOptions {
  enabled?: boolean;
  dir?: string;
  intervalSec?: number;
}

export interface EquityReadOptions {
  /** Epoch ms; only samples at or after it are returned. Omitted: everything on file. */
  since?: number;
  maxPoints?: number;
  /** Where a day starts, in minutes east of UTC. */
  dayOffsetMinutes?: number;
}

export interface EquityHistoryResult {
  recordingSince: number | null;
  points: EquityHistoryPointPayload[];
  days: EquityHistoryDayPayload[];
  summary: EquityHistorySummaryPayload | null;
}

const EMPTY_RESULT: EquityHistoryResult = { recordingSince: null, points: [], days: [], summary: null };

/**
 * Durable balance/equity history, one sample per account per interval.
 *
 * The EA sends ACCOUNT_INFO every second whether or not a phone is
 * connected, and wsServer.ts already reads its balance and equity for the
 * risk guards. This class writes those down, so an equity curve, drawdown
 * and daily results exist beyond the 120 in-memory readings the app keeps
 * per session. Balance and equity cover every trade on the account --
 * hand-opened ones included -- which the trade journal cannot: the EA only
 * reports its own deals (BridgeEA.mq5's OnTradeTransaction filters on
 * IsOurMagic).
 *
 * Differences from persistence/tradeJournal.ts, each deliberate:
 *   - Writes are asynchronous and queued per file. `observe` runs on every
 *     ACCOUNT_INFO frame, on the same thread that relays orders, so it must
 *     never wait on the disk.
 *   - One file per account per MONTH, so a read opens only the months it
 *     needs and no file grows without bound.
 *   - A write failure is logged (rate-limited). It still never throws:
 *     losing a sample must not disturb trade handling.
 *
 * What is lost on a crash: the interval still open in memory, at most
 * `intervalSec` of one account's readings. `flush` writes it on a clean
 * shutdown.
 *
 * Not recorded: deposits and withdrawals. The EA does not report them, so a
 * transfer is stored as the balance and equity step it caused and nothing
 * here guesses which steps were transfers -- a guess that mislabelled a
 * real loss as a withdrawal would hide it.
 */
export class EquityJournal {
  private readonly enabled: boolean;
  private readonly dir: string;
  private readonly intervalMs: number;

  private readonly open = new Map<string, OpenBucket>();
  /** Last queued write per file, so appends to one file never interleave. */
  private readonly writeTail = new Map<string, Promise<void>>();
  private readonly oldestSampleByAccount = new Map<string, number>();
  private dirReady: Promise<void> | undefined;
  private lastWriteErrorLogAt = 0;
  private writeErrorsSinceLog = 0;

  constructor(options: EquityJournalOptions = {}) {
    this.enabled = options.enabled ?? config.equityHistory.enabled;
    this.dir = options.dir ?? config.equityHistory.dir;
    this.intervalMs = Math.max(1, options.intervalSec ?? config.equityHistory.intervalSec) * 1000;
  }

  get recording(): boolean {
    return this.enabled;
  }

  get intervalSec(): number {
    return this.intervalMs / 1000;
  }

  /**
   * Takes one balance/equity reading. Cheap and synchronous: it updates the
   * account's open interval in memory, and only when a reading arrives in a
   * LATER interval is the finished one queued for writing.
   */
  observe(accountId: string, balance: number, equity: number, now: number = Date.now()): void {
    if (!this.enabled) return;
    if (!Number.isFinite(balance) || !Number.isFinite(equity)) return;

    const t = Math.floor(now / this.intervalMs) * this.intervalMs;
    const bucket = this.open.get(accountId);
    if (bucket && bucket.t === t) {
      bucket.b = balance;
      bucket.e = equity;
      if (equity > bucket.h) {
        bucket.h = equity;
        bucket.highAt = now;
      }
      if (equity < bucket.l) {
        bucket.l = equity;
        bucket.lowAt = now;
      }
      return;
    }
    // A different interval -- normally the next one. A clock stepped
    // backwards lands here too: the open interval is written as it stands
    // and `read` restores time order.
    if (bucket) this.append(accountId, bucket);
    this.open.set(accountId, { t, b: balance, e: equity, h: equity, l: equity, highAt: now, lowAt: now });
  }

  /** Writes every open interval and waits for the disk. For a clean shutdown. */
  async flush(): Promise<void> {
    for (const [accountId, bucket] of this.open) this.append(accountId, bucket);
    this.open.clear();
    await this.drain();
  }

  /**
   * The recorded history of one account: chart points, one row per day and
   * a summary. See EquityHistoryPayload (schemas/types.ts) for what each
   * part means.
   *
   * The interval still open in memory is included as the newest sample, so
   * a reply is never up to one interval stale.
   */
  async read(accountId: string, options: EquityReadOptions = {}): Promise<EquityHistoryResult> {
    if (!this.enabled) return EMPTY_RESULT;
    await this.drain();

    const since = options.since;
    const months = await this.monthsOnFile(accountId);
    const wanted = since === undefined ? months : monthsCovering(months, monthKey(since));

    const rows: StoredRow[] = [];
    for (const month of wanted) {
      // Awaited one file at a time: each parse is a few milliseconds, and
      // yielding between them keeps a long "All" read from holding up the
      // order path.
      rows.push(...(await this.readMonth(accountId, month)));
    }
    const live = this.open.get(accountId);
    if (live) rows.push(toStoredRow(live));
    if (!isSortedByTime(rows)) rows.sort((a, b) => a.t - b.t);

    const recordingSince = await this.oldestSample(accountId, months, wanted, rows);

    let prior: StoredRow | undefined;
    let inRange = rows;
    if (since !== undefined) {
      const firstInRange = rows.findIndex((row) => row.t >= since);
      if (firstInRange === -1) {
        return { recordingSince, points: [], days: [], summary: null };
      }
      prior = firstInRange > 0 ? rows[firstInRange - 1] : undefined;
      inRange = rows.slice(firstInRange);
    }
    if (inRange.length === 0) return { recordingSince, points: [], days: [], summary: null };

    const maxPoints = clampInt(options.maxPoints ?? DEFAULT_MAX_POINTS, EQUITY_HISTORY_MIN_POINTS, EQUITY_HISTORY_MAX_POINTS);
    const offsetMs = (options.dayOffsetMinutes ?? 0) * 60_000;
    return {
      recordingSince,
      points: buildPoints(inRange, maxPoints),
      days: buildDays(prior, inRange, offsetMs),
      summary: buildSummary(prior, inRange),
    };
  }

  private async drain(): Promise<void> {
    await Promise.all([...this.writeTail.values()]);
  }

  private append(accountId: string, bucket: OpenBucket): void {
    const file = this.filePath(accountId, monthKey(bucket.t));
    const line = `${JSON.stringify(toStoredRow(bucket))}\n`;
    const tail = (this.writeTail.get(file) ?? Promise.resolve())
      .then(() => this.ensureDir())
      .then(() => fsp.appendFile(file, line))
      .catch((err: unknown) => this.reportWriteError(file, err));
    this.writeTail.set(file, tail);
    void tail.then(() => {
      if (this.writeTail.get(file) === tail) this.writeTail.delete(file);
    });
  }

  private ensureDir(): Promise<void> {
    this.dirReady ??= fsp.mkdir(this.dir, { recursive: true }).then(
      () => undefined,
      (err: unknown) => {
        this.dirReady = undefined;
        throw err;
      }
    );
    return this.dirReady;
  }

  private reportWriteError(file: string, err: unknown): void {
    // The folder may have been removed under a running bridge; make the
    // next write create it again rather than fail forever.
    this.dirReady = undefined;
    this.writeErrorsSinceLog++;
    const now = Date.now();
    if (now - this.lastWriteErrorLogAt < WRITE_ERROR_LOG_INTERVAL_MS) return;
    this.lastWriteErrorLogAt = now;
    logger.error("Could not write equity history; samples are being lost", {
      file,
      error: err instanceof Error ? err.message : String(err),
      failedWrites: this.writeErrorsSinceLog,
    });
    this.writeErrorsSinceLog = 0;
  }

  /**
   * `<dir>/<account>.equity-<YYYY-MM>.jsonl`. An account id can be
   * `<login>:<label>` (BridgeEA.mq5's InpAccountInstanceLabel), and a colon
   * in a Windows file name addresses an NTFS alternate data stream instead
   * of naming a file -- so anything outside a conservative set becomes `_`.
   * That also removes every path separator.
   */
  private filePath(accountId: string, month: string): string {
    return path.join(this.dir, `${fileStem(accountId)}.equity-${month}.jsonl`);
  }

  /** The months this account has a file for, oldest first. */
  private async monthsOnFile(accountId: string): Promise<string[]> {
    const prefix = `${fileStem(accountId)}.equity-`;
    let names: string[];
    try {
      names = await fsp.readdir(this.dir);
    } catch {
      return []; // no folder yet: nothing has been written
    }
    return names
      .filter((name) => name.startsWith(prefix) && name.endsWith(".jsonl"))
      .map((name) => name.slice(prefix.length, -".jsonl".length))
      .filter((month) => /^\d{4}-\d{2}$/.test(month))
      .sort();
  }

  private async readMonth(accountId: string, month: string): Promise<StoredRow[]> {
    let raw: string;
    try {
      raw = await fsp.readFile(this.filePath(accountId, month), "utf8");
    } catch {
      return [];
    }
    const rows: StoredRow[] = [];
    for (const line of raw.split("\n")) {
      if (line.length === 0) continue;
      const row = parseRow(line);
      // A torn last line from a crash mid-append is expected, not
      // exceptional -- skip it rather than fail the whole read.
      if (row) rows.push(row);
    }
    return rows;
  }

  /**
   * Time of the oldest sample held for this account. Looked up once and
   * then remembered: samples are only ever added later in time, and without
   * this every short-range read would re-open the oldest month just to read
   * its first line. (Deleting old files under a running bridge leaves the
   * remembered value stale until a restart.)
   */
  private async oldestSample(
    accountId: string,
    months: string[],
    alreadyRead: string[],
    rows: StoredRow[]
  ): Promise<number | null> {
    const known = this.oldestSampleByAccount.get(accountId);
    if (known !== undefined) return known;
    const oldest =
      months.length === 0 || alreadyRead[0] === months[0]
        ? rows[0]?.t
        : ((await this.readMonth(accountId, months[0]))[0]?.t ?? rows[0]?.t);
    if (oldest !== undefined) this.oldestSampleByAccount.set(accountId, oldest);
    return oldest ?? null;
  }
}

function fileStem(accountId: string): string {
  const stem = accountId.replace(/[^A-Za-z0-9._-]/g, "_");
  return stem.length > 0 ? stem : "_";
}

function monthKey(epochMs: number): string {
  return new Date(epochMs).toISOString().slice(0, 7);
}

/**
 * The files a read from `sinceMonth` needs: that month and every later one,
 * plus the newest EARLIER month. The earlier one is where the last sample
 * before `since` lives when `since` falls at the very start of a month's
 * data -- and that sample is the range's starting equity.
 */
function monthsCovering(months: string[], sinceMonth: string): string[] {
  const firstWanted = months.findIndex((month) => month >= sinceMonth);
  if (firstWanted === -1) return months.slice(-1);
  return months.slice(Math.max(0, firstWanted - 1));
}

function toStoredRow(bucket: OpenBucket): StoredRow {
  const row: StoredRow = { t: bucket.t, b: bucket.b, e: bucket.e, h: bucket.h, l: bucket.l };
  if (bucket.highAt < bucket.lowAt) row.hf = 1;
  return row;
}

function parseRow(line: string): StoredRow | undefined {
  let value: unknown;
  try {
    value = JSON.parse(line);
  } catch {
    return undefined;
  }
  if (typeof value !== "object" || value === null) return undefined;
  const { t, b, e, h, l, hf } = value as Record<string, unknown>;
  if (!isFiniteNumber(t) || !isFiniteNumber(b) || !isFiniteNumber(e) || !isFiniteNumber(h) || !isFiniteNumber(l)) {
    return undefined;
  }
  const row: StoredRow = { t, b, e, h, l };
  if (hf === 1) row.hf = 1;
  return row;
}

function isFiniteNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

function isSortedByTime(rows: StoredRow[]): boolean {
  for (let i = 1; i < rows.length; i++) {
    if (rows[i].t < rows[i - 1].t) return false;
  }
  return true;
}

function clampInt(value: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, Math.trunc(value)));
}

function round2(n: number): number {
  return Math.round(n * 100) / 100;
}

/** Merges neighbouring samples down to at most `maxPoints`, keeping each group's extremes. */
function buildPoints(rows: StoredRow[], maxPoints: number): EquityHistoryPointPayload[] {
  const groupSize = Math.ceil(rows.length / maxPoints);
  const points: EquityHistoryPointPayload[] = [];
  for (let start = 0; start < rows.length; start += groupSize) {
    const end = Math.min(start + groupSize, rows.length);
    const last = rows[end - 1];
    let high = last.h;
    let low = last.l;
    for (let i = start; i < end - 1; i++) {
      if (rows[i].h > high) high = rows[i].h;
      if (rows[i].l < low) low = rows[i].l;
    }
    points.push({ timestamp: last.t, balance: last.b, equity: last.e, high, low });
  }
  return points;
}

function buildDays(prior: StoredRow | undefined, rows: StoredRow[], offsetMs: number): EquityHistoryDayPayload[] {
  const days: EquityHistoryDayPayload[] = [];
  let previous = prior;
  let dayIndex: number | undefined;
  let day: EquityHistoryDayPayload | undefined;

  for (const row of rows) {
    const index = Math.floor((row.t + offsetMs) / DAY_MS);
    if (day === undefined || index !== dayIndex) {
      if (day) days.push(day);
      dayIndex = index;
      // The previous sample's close, when there is one, so a move made
      // while nothing was recorded lands in the day it was first seen.
      const open = previous ? previous.e : row.e;
      day = {
        day: new Date(index * DAY_MS).toISOString().slice(0, 10),
        open,
        close: row.e,
        high: Math.max(open, row.h),
        low: Math.min(open, row.l),
        balanceOpen: previous ? previous.b : row.b,
        balanceClose: row.b,
      };
    } else {
      day.close = row.e;
      day.balanceClose = row.b;
      if (row.h > day.high) day.high = row.h;
      if (row.l < day.low) day.low = row.l;
    }
    previous = row;
  }
  if (day) days.push(day);
  return days.length > MAX_DAYS ? days.slice(-MAX_DAYS) : days;
}

function buildSummary(prior: StoredRow | undefined, rows: StoredRow[]): EquityHistorySummaryPayload {
  const first = rows[0];
  const last = rows[rows.length - 1];

  // The range starts from the last sample before it when one exists;
  // otherwise the peak is whatever the first sample establishes.
  let peak = prior ? prior.e : Number.NEGATIVE_INFINITY;
  let peakAt: number | null = prior ? prior.t : null;
  let worst: EquityDrawdownPayload = { amount: 0, percent: 0, peakAt: null, troughAt: null };

  const raise = (value: number, at: number): void => {
    if (value > peak) {
      peak = value;
      peakAt = at;
    }
  };
  const fallTo = (value: number, at: number): void => {
    // Percent of the peak, not money, decides which fall was the worst: a
    // 500 fall from 100,000 is a smaller drawdown than a 300 fall from 5,000.
    if (!(peak > 0)) return;
    const amount = peak - value;
    const percent = (amount / peak) * 100;
    if (percent > worst.percent) worst = { amount, percent, peakAt, troughAt: at };
  };

  for (const row of rows) {
    if (row.hf === 1) {
      raise(row.h, row.t);
      fallTo(row.l, row.t);
    } else {
      fallTo(row.l, row.t);
      raise(row.h, row.t);
      // Low first, then a new high: the interval may still have ended below it.
      fallTo(row.e, row.t);
    }
  }

  const currentAmount = Math.max(0, peak - last.e);
  return {
    startEquity: prior ? prior.e : first.e,
    endEquity: last.e,
    startBalance: prior ? prior.b : first.b,
    endBalance: last.b,
    peakEquity: peak,
    maxDrawdown: { ...worst, amount: round2(worst.amount), percent: round2(worst.percent) },
    currentDrawdown: {
      amount: round2(currentAmount),
      percent: peak > 0 ? round2((currentAmount / peak) * 100) : 0,
      peakAt: null,
      troughAt: null,
    },
  };
}
