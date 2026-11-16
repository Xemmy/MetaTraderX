import { afterEach, beforeEach, describe, expect, it } from "vitest";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { EquityJournal } from "../src/persistence/equityJournal";

const SEC = 1000;
const MIN = 60 * SEC;
/** 2026-11-16 10:00:00 UTC -- on a 5-minute boundary, mid-month. */
const T0 = Date.UTC(2026, 10, 16, 10, 0, 0);
const ACCOUNT = "acc-1";

describe("EquityJournal", () => {
  let dir: string;
  let journal: EquityJournal;

  beforeEach(() => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "equity-journal-test-"));
    journal = new EquityJournal({ enabled: true, dir, intervalSec: 300 });
  });

  afterEach(() => {
    fs.rmSync(dir, { recursive: true, force: true });
  });

  /** One flat interval at `equity`, `intervals` five-minute steps after T0. */
  function flat(intervals: number, equity: number, balance = equity, accountId = ACCOUNT): void {
    journal.observe(accountId, balance, equity, T0 + intervals * 5 * MIN);
  }

  function filesOnDisk(): string[] {
    return fs.existsSync(dir) ? fs.readdirSync(dir).sort() : [];
  }

  it("holds nothing for an account it has never seen", async () => {
    expect(await journal.read(ACCOUNT)).toEqual({ recordingSince: null, points: [], days: [], summary: null });
  });

  it("keeps one sample per interval: its last balance and equity, and its equity extremes", async () => {
    journal.observe(ACCOUNT, 1000, 1000, T0 + 1 * SEC);
    journal.observe(ACCOUNT, 1000, 1010, T0 + 60 * SEC);
    journal.observe(ACCOUNT, 1000, 990, T0 + 120 * SEC);
    journal.observe(ACCOUNT, 1002, 1005, T0 + 200 * SEC);
    journal.observe(ACCOUNT, 1002, 1006, T0 + 5 * MIN + 1 * SEC);

    const { points } = await journal.read(ACCOUNT);
    expect(points).toEqual([
      { timestamp: T0, balance: 1002, equity: 1005, high: 1010, low: 990 },
      { timestamp: T0 + 5 * MIN, balance: 1002, equity: 1006, high: 1006, low: 1006 },
    ]);
  });

  it("includes the interval still open in memory, before anything is on disk", async () => {
    journal.observe(ACCOUNT, 500, 498, T0 + 10 * SEC);
    expect(filesOnDisk()).toEqual([]);
    const { points, recordingSince } = await journal.read(ACCOUNT);
    expect(points).toEqual([{ timestamp: T0, balance: 500, equity: 498, high: 498, low: 498 }]);
    expect(recordingSince).toBe(T0);
  });

  it("writes a finished interval to that month's file as one line", async () => {
    journal.observe(ACCOUNT, 1000, 1000, T0 + 1 * SEC);
    journal.observe(ACCOUNT, 1000, 1010, T0 + 60 * SEC); // the high...
    journal.observe(ACCOUNT, 1000, 990, T0 + 120 * SEC); // ...then the low
    flat(1, 995);
    await journal.read(ACCOUNT); // a read waits for queued writes

    expect(filesOnDisk()).toEqual(["acc-1.equity-2026-11.jsonl"]);
    const lines = fs.readFileSync(path.join(dir, "acc-1.equity-2026-11.jsonl"), "utf8").trim().split("\n");
    expect(lines.map((line) => JSON.parse(line))).toEqual([{ t: T0, b: 1000, e: 990, h: 1010, l: 990, hf: 1 }]);
  });

  it("flush writes the open interval, and a later read sees it exactly once", async () => {
    flat(0, 750);
    await journal.flush();
    const lines = fs.readFileSync(path.join(dir, "acc-1.equity-2026-11.jsonl"), "utf8").trim().split("\n");
    expect(lines).toHaveLength(1);
    expect((await journal.read(ACCOUNT)).points).toHaveLength(1);
  });

  it("is still there after a restart", async () => {
    flat(0, 1000);
    flat(1, 1020);
    await journal.flush();

    const restarted = new EquityJournal({ enabled: true, dir, intervalSec: 300 });
    const { points, recordingSince } = await restarted.read(ACCOUNT);
    expect(points.map((p) => p.equity)).toEqual([1000, 1020]);
    expect(recordingSince).toBe(T0);
  });

  it("keeps accounts apart", async () => {
    flat(0, 1000, 1000, "acc-1");
    flat(0, 5000, 5000, "acc-2");
    await journal.flush();
    expect((await journal.read("acc-1")).points.map((p) => p.equity)).toEqual([1000]);
    expect((await journal.read("acc-2")).points.map((p) => p.equity)).toEqual([5000]);
  });

  it("starts a new file when the month changes, and reads across both in order", async () => {
    const lastOfNovember = Date.UTC(2026, 10, 30, 23, 55, 0);
    journal.observe(ACCOUNT, 1000, 1000, lastOfNovember + 10 * SEC);
    journal.observe(ACCOUNT, 1000, 1010, lastOfNovember + 5 * MIN + 10 * SEC);
    journal.observe(ACCOUNT, 1000, 1020, lastOfNovember + 10 * MIN + 10 * SEC);
    await journal.flush();

    expect(filesOnDisk()).toEqual(["acc-1.equity-2026-11.jsonl", "acc-1.equity-2026-12.jsonl"]);
    expect((await journal.read(ACCOUNT)).points.map((p) => p.equity)).toEqual([1000, 1010, 1020]);
  });

  it("starts a range from the last sample before it, even when that sits in the month before", async () => {
    const lastOfNovember = Date.UTC(2026, 10, 30, 23, 55, 0);
    const firstOfDecember = Date.UTC(2026, 11, 1, 0, 0, 0);
    journal.observe(ACCOUNT, 1000, 1000, lastOfNovember + 10 * SEC);
    journal.observe(ACCOUNT, 1000, 1030, firstOfDecember + 10 * SEC);
    journal.observe(ACCOUNT, 1000, 1040, firstOfDecember + 5 * MIN + 10 * SEC);
    await journal.flush();

    const { points, days, summary, recordingSince } = await journal.read(ACCOUNT, { since: firstOfDecember });
    expect(points.map((p) => p.equity)).toEqual([1030, 1040]);
    expect(summary?.startEquity).toBe(1000);
    expect(summary?.endEquity).toBe(1040);
    expect(days).toEqual([
      { day: "2026-12-01", open: 1000, close: 1040, high: 1040, low: 1000, balanceOpen: 1000, balanceClose: 1000 },
    ]);
    expect(recordingSince).toBe(lastOfNovember);
  });

  it("reports the oldest sample it holds even when asked for a short, recent range", async () => {
    // Three months on file; a read from mid-November opens only October
    // (for the starting equity) and November, and must still find September.
    const september = Date.UTC(2026, 8, 5, 12, 0, 0);
    const october = Date.UTC(2026, 9, 5, 12, 0, 0);
    journal.observe(ACCOUNT, 800, 800, september);
    journal.observe(ACCOUNT, 900, 900, october);
    flat(0, 1000);
    flat(1, 1001);
    await journal.flush();
    const result = await journal.read(ACCOUNT, { since: T0 + 5 * MIN });
    expect(result.points.map((p) => p.equity)).toEqual([1001]);
    expect(result.summary?.startEquity).toBe(1000);
    expect(result.recordingSince).toBe(september);
  });

  it("answers an empty range without samples, but still says when recording began", async () => {
    flat(0, 1000);
    await journal.flush();
    const result = await journal.read(ACCOUNT, { since: T0 + 24 * 60 * MIN });
    expect(result).toEqual({ recordingSince: T0, points: [], days: [], summary: null });
  });

  describe("merging down to maxPoints", () => {
    it("returns every sample when they already fit", async () => {
      for (let i = 0; i < 12; i++) flat(i, 1000 + i);
      expect((await journal.read(ACCOUNT, { maxPoints: 12 })).points).toHaveLength(12);
    });

    it("merges neighbours and keeps each group's high and low", async () => {
      for (let i = 0; i < 40; i++) flat(i, 1000);
      // One spike up and one down, inside intervals that end back at 1000.
      journal.observe(ACCOUNT, 1000, 1500, T0 + 40 * 5 * MIN + 10 * SEC);
      journal.observe(ACCOUNT, 1000, 1000, T0 + 40 * 5 * MIN + 20 * SEC);
      journal.observe(ACCOUNT, 1000, 400, T0 + 41 * 5 * MIN + 10 * SEC);
      journal.observe(ACCOUNT, 1000, 1000, T0 + 41 * 5 * MIN + 20 * SEC);
      for (let i = 42; i < 80; i++) flat(i, 1000);

      const { points } = await journal.read(ACCOUNT, { maxPoints: 10 });
      expect(points).toHaveLength(10);
      expect(points.every((p) => p.equity === 1000)).toBe(true);
      expect(Math.max(...points.map((p) => p.high))).toBe(1500);
      expect(Math.min(...points.map((p) => p.low))).toBe(400);
      expect(points[points.length - 1].timestamp).toBe(T0 + 79 * 5 * MIN);
    });

    it("never returns fewer than the 10-point floor allows nor more than asked", async () => {
      for (let i = 0; i < 95; i++) flat(i, 1000 + i);
      expect((await journal.read(ACCOUNT, { maxPoints: 20 })).points.length).toBeLessThanOrEqual(20);
      // Below the schema's floor is clamped up, not honoured.
      expect((await journal.read(ACCOUNT, { maxPoints: 1 })).points.length).toBeGreaterThan(1);
    });
  });

  describe("day rows", () => {
    const evening = Date.UTC(2026, 10, 16, 22, 0, 0);

    beforeEach(() => {
      journal.observe(ACCOUNT, 1000, 1000, evening); //            16th 22:00 UTC
      journal.observe(ACCOUNT, 1000, 1040, evening + 90 * MIN); // 16th 23:30 UTC
      journal.observe(ACCOUNT, 1010, 980, evening + 150 * MIN); // 17th 00:30 UTC
      journal.observe(ACCOUNT, 1010, 1015, evening + 600 * MIN); // 17th 08:00 UTC
    });

    it("splits on UTC midnight by default and opens a day at the previous close", async () => {
      const { days } = await journal.read(ACCOUNT);
      expect(days).toEqual([
        { day: "2026-11-16", open: 1000, close: 1040, high: 1040, low: 1000, balanceOpen: 1000, balanceClose: 1000 },
        { day: "2026-11-17", open: 1040, close: 1015, high: 1040, low: 980, balanceOpen: 1000, balanceClose: 1010 },
      ]);
    });

    it("moves the boundary with dayOffsetMinutes", async () => {
      // UTC+1: 23:30 UTC on the 16th is already 00:30 on the 17th.
      const { days } = await journal.read(ACCOUNT, { dayOffsetMinutes: 60 });
      expect(days.map((d) => [d.day, d.open, d.close])).toEqual([
        ["2026-11-16", 1000, 1000],
        ["2026-11-17", 1000, 1015],
      ]);
    });

    it("handles a boundary west of UTC", async () => {
      // UTC-5: everything up to 05:00 UTC on the 17th still belongs to the 16th.
      const { days } = await journal.read(ACCOUNT, { dayOffsetMinutes: -300 });
      expect(days.map((d) => [d.day, d.open, d.close])).toEqual([
        ["2026-11-16", 1000, 980],
        ["2026-11-17", 980, 1015],
      ]);
    });
  });

  describe("drawdown", () => {
    it("measures the worst fall from a peak, and how far the latest equity sits below the peak", async () => {
      flat(0, 1000);
      flat(1, 1100);
      flat(2, 990);
      flat(3, 1050);
      const { summary } = await journal.read(ACCOUNT);
      expect(summary).toEqual({
        startEquity: 1000,
        endEquity: 1050,
        startBalance: 1000,
        endBalance: 1050,
        peakEquity: 1100,
        maxDrawdown: { amount: 110, percent: 10, peakAt: T0 + 5 * MIN, troughAt: T0 + 10 * MIN },
        currentDrawdown: { amount: 50, percent: 4.55, peakAt: null, troughAt: null },
      });
    });

    it("reports no drawdown for an account that only rose", async () => {
      flat(0, 1000);
      flat(1, 1010);
      flat(2, 1020);
      const { summary } = await journal.read(ACCOUNT);
      expect(summary?.maxDrawdown).toEqual({ amount: 0, percent: 0, peakAt: null, troughAt: null });
      expect(summary?.currentDrawdown.amount).toBe(0);
    });

    it("picks the larger percentage fall, not the larger money fall", async () => {
      flat(0, 1_000);
      flat(1, 900); //      100 of money, 10% of the peak
      flat(2, 100_000);
      flat(3, 99_400); //   600 of money, 0.6% of the peak
      const { summary } = await journal.read(ACCOUNT);
      expect(summary?.maxDrawdown.percent).toBe(10);
      expect(summary?.maxDrawdown.amount).toBe(100);
    });

    it("counts a fall inside one interval from its high when the high came first", async () => {
      flat(0, 100);
      journal.observe(ACCOUNT, 100, 105, T0 + 5 * MIN + 10 * SEC);
      journal.observe(ACCOUNT, 100, 90, T0 + 5 * MIN + 20 * SEC);
      const { summary } = await journal.read(ACCOUNT);
      expect(summary?.maxDrawdown.amount).toBe(15);
      expect(summary?.maxDrawdown.percent).toBe(14.29);
    });

    it("counts it from the earlier peak when the low came first", async () => {
      flat(0, 100);
      journal.observe(ACCOUNT, 100, 90, T0 + 5 * MIN + 10 * SEC);
      journal.observe(ACCOUNT, 100, 105, T0 + 5 * MIN + 20 * SEC);
      const { summary } = await journal.read(ACCOUNT);
      expect(summary?.maxDrawdown.amount).toBe(10);
      expect(summary?.maxDrawdown.percent).toBe(10);
      expect(summary?.peakEquity).toBe(105);
    });

    it("is computed on every sample, so asking for few points cannot hide it", async () => {
      for (let i = 0; i < 60; i++) flat(i, 1000);
      journal.observe(ACCOUNT, 1000, 700, T0 + 60 * 5 * MIN + 10 * SEC);
      journal.observe(ACCOUNT, 1000, 1000, T0 + 60 * 5 * MIN + 20 * SEC);
      for (let i = 61; i < 120; i++) flat(i, 1000);
      const { summary, points } = await journal.read(ACCOUNT, { maxPoints: 10 });
      expect(points).toHaveLength(10);
      expect(summary?.maxDrawdown.percent).toBe(30);
    });

    it("measures a range against the equity it started from", async () => {
      flat(0, 2000);
      flat(1, 1800);
      flat(2, 1900);
      // From the second sample on: started at 2000 (the sample before), fell to 1800.
      const { summary } = await journal.read(ACCOUNT, { since: T0 + 5 * MIN });
      expect(summary?.startEquity).toBe(2000);
      expect(summary?.maxDrawdown).toEqual({ amount: 200, percent: 10, peakAt: T0, troughAt: T0 + 5 * MIN });
    });
  });

  describe("robustness", () => {
    it("skips a torn or malformed line instead of failing the read", async () => {
      fs.writeFileSync(
        path.join(dir, "acc-1.equity-2026-11.jsonl"),
        [
          JSON.stringify({ t: T0, b: 1000, e: 1000, h: 1000, l: 1000 }),
          "not json at all",
          JSON.stringify({ t: T0 + 5 * MIN, b: 1000, e: "1010", h: 1010, l: 1010 }),
          JSON.stringify({ t: T0 + 10 * MIN, b: 1000, e: 1020, h: 1020, l: 1020 }),
          '{"t":' + (T0 + 15 * MIN) + ',"b":1000,"e":10',
        ].join("\n")
      );
      expect((await journal.read(ACCOUNT)).points.map((p) => p.equity)).toEqual([1000, 1020]);
    });

    it("ignores a reading that is not a finite number", async () => {
      journal.observe(ACCOUNT, Number.NaN, 1000, T0);
      journal.observe(ACCOUNT, 1000, Number.POSITIVE_INFINITY, T0);
      expect((await journal.read(ACCOUNT)).points).toEqual([]);
    });

    it("restores time order when the clock stepped backwards", async () => {
      flat(2, 1020);
      flat(0, 1000);
      flat(3, 1030);
      expect((await journal.read(ACCOUNT)).points.map((p) => p.timestamp)).toEqual([T0, T0 + 10 * MIN, T0 + 15 * MIN]);
    });

    it("gives an account id with a colon a file name without one", async () => {
      // BridgeEA's InpAccountInstanceLabel makes ids like "<login>:<label>";
      // a colon in a Windows file name addresses an alternate data stream.
      flat(0, 1000, 1000, "25049779:Grid");
      await journal.flush();
      expect(filesOnDisk()).toEqual(["25049779_Grid.equity-2026-11.jsonl"]);
      expect((await journal.read("25049779:Grid")).points).toHaveLength(1);
      expect((await journal.read("25049779")).points).toEqual([]);
    });

    it("cannot be steered outside its folder by an account id", async () => {
      flat(0, 1000, 1000, "../../evil");
      await journal.flush();
      expect(filesOnDisk()).toEqual([".._.._evil.equity-2026-11.jsonl"]);
      expect(fs.existsSync(path.join(dir, "..", "..", "evil.equity-2026-11.jsonl"))).toBe(false);
    });

    it("does not throw when the folder cannot be written, and keeps answering reads", async () => {
      const blocker = path.join(dir, "blocker");
      fs.writeFileSync(blocker, "a file where the folder should be");
      const blocked = new EquityJournal({ enabled: true, dir: path.join(blocker, "equity"), intervalSec: 300 });
      blocked.observe(ACCOUNT, 1000, 1000, T0);
      blocked.observe(ACCOUNT, 1000, 1010, T0 + 5 * MIN);
      await expect(blocked.flush()).resolves.toBeUndefined();
      await expect(blocked.read(ACCOUNT)).resolves.toEqual({ recordingSince: null, points: [], days: [], summary: null });
    });

    it("writes again once the folder is back", async () => {
      flat(0, 1000);
      flat(1, 1010);
      await journal.read(ACCOUNT);
      fs.rmSync(dir, { recursive: true, force: true });
      flat(2, 1020);
      flat(3, 1030);
      await journal.flush();
      expect(filesOnDisk()).toEqual(["acc-1.equity-2026-11.jsonl"]);
    });
  });

  describe("switched off", () => {
    it("records nothing, writes nothing and reads as empty", async () => {
      const off = new EquityJournal({ enabled: false, dir, intervalSec: 300 });
      off.observe(ACCOUNT, 1000, 1000, T0);
      off.observe(ACCOUNT, 1000, 1010, T0 + 5 * MIN);
      await off.flush();
      expect(filesOnDisk()).toEqual([]);
      expect(await off.read(ACCOUNT)).toEqual({ recordingSince: null, points: [], days: [], summary: null });
      expect(off.recording).toBe(false);
    });
  });

  it("reports its sample width", () => {
    expect(journal.intervalSec).toBe(300);
    expect(journal.recording).toBe(true);
  });
});
