import { afterEach, beforeEach, describe, expect, it } from "vitest";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import { TradeJournal, TradeJournalEntry } from "../src/persistence/tradeJournal";

function makeEntry(overrides: Partial<TradeJournalEntry> = {}): TradeJournalEntry {
  return {
    accountId: "acc-1",
    ticket: 12345,
    orderId: "order-1",
    symbol: "EURUSD",
    status: "CLOSED",
    price: 1.085,
    volume: 0.1,
    profit: 12.5,
    commission: -0.2,
    swap: -0.05,
    netRealizedPnl: 12.25,
    timestamp: 1700000000000,
    tranche: "T1",
    ...overrides,
  };
}

describe("TradeJournal", () => {
  let dir: string;
  let journal: TradeJournal;

  beforeEach(() => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "trade-journal-test-"));
    journal = new TradeJournal({ enabled: true, dir });
  });

  afterEach(() => {
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("returns an empty array for an account with no journal file yet", () => {
    expect(journal.read("acc-1")).toEqual([]);
  });

  it("round-trips a single recorded entry", () => {
    const entry = makeEntry();
    journal.record("acc-1", entry);
    expect(journal.read("acc-1")).toEqual([entry]);
  });

  it("returns entries newest-first", () => {
    journal.record("acc-1", makeEntry({ ticket: 1, timestamp: 100 }));
    journal.record("acc-1", makeEntry({ ticket: 2, timestamp: 200 }));
    journal.record("acc-1", makeEntry({ ticket: 3, timestamp: 300 }));
    const tickets = journal.read("acc-1").map((e) => e.ticket);
    expect(tickets).toEqual([3, 2, 1]);
  });

  it("keeps separate accounts in separate files", () => {
    journal.record("acc-1", makeEntry({ ticket: 1 }));
    journal.record("acc-2", makeEntry({ ticket: 2, accountId: "acc-2" }));
    expect(journal.read("acc-1").map((e) => e.ticket)).toEqual([1]);
    expect(journal.read("acc-2").map((e) => e.ticket)).toEqual([2]);
  });

  it("filters by symbol", () => {
    journal.record("acc-1", makeEntry({ ticket: 1, symbol: "EURUSD" }));
    journal.record("acc-1", makeEntry({ ticket: 2, symbol: "XAUUSD" }));
    const result = journal.read("acc-1", { symbol: "XAUUSD" });
    expect(result.map((e) => e.ticket)).toEqual([2]);
  });

  it("filters by since (inclusive)", () => {
    journal.record("acc-1", makeEntry({ ticket: 1, timestamp: 100 }));
    journal.record("acc-1", makeEntry({ ticket: 2, timestamp: 200 }));
    journal.record("acc-1", makeEntry({ ticket: 3, timestamp: 300 }));
    const result = journal.read("acc-1", { since: 200 });
    expect(result.map((e) => e.ticket).sort()).toEqual([2, 3]);
  });

  it("respects a custom limit", () => {
    for (let i = 0; i < 5; i++) journal.record("acc-1", makeEntry({ ticket: i, timestamp: i }));
    expect(journal.read("acc-1", { limit: 2 })).toHaveLength(2);
  });

  it("hard-caps limit at 1000 even if a larger limit is requested", () => {
    journal.record("acc-1", makeEntry());
    const result = journal.read("acc-1", { limit: 1_000_000 });
    expect(result).toHaveLength(1);
  });

  it("defaults to 200 entries when no limit is given", () => {
    for (let i = 0; i < 250; i++) journal.record("acc-1", makeEntry({ ticket: i, timestamp: i }));
    expect(journal.read("acc-1")).toHaveLength(200);
  });

  it("tolerates a malformed trailing line (crash mid-append) without failing the whole read", () => {
    journal.record("acc-1", makeEntry({ ticket: 1 }));
    fs.appendFileSync(path.join(dir, "acc-1.jsonl"), '{"ticket":2,"symbol":"EUR');
    const result = journal.read("acc-1");
    expect(result.map((e) => e.ticket)).toEqual([1]);
  });

  it("does nothing when disabled -- record is a no-op and no file is created", () => {
    const disabled = new TradeJournal({ enabled: false, dir });
    disabled.record("acc-1", makeEntry());
    expect(fs.existsSync(path.join(dir, "acc-1.jsonl"))).toBe(false);
    expect(disabled.read("acc-1")).toEqual([]);
  });

  it("records an UNKNOWN symbol as-is rather than rejecting it", () => {
    journal.record("acc-1", makeEntry({ symbol: "UNKNOWN" }));
    expect(journal.read("acc-1")[0].symbol).toBe("UNKNOWN");
  });

  it("records a FILLED entry with no netRealizedPnl", () => {
    journal.record("acc-1", makeEntry({ status: "FILLED", netRealizedPnl: undefined }));
    const result = journal.read("acc-1");
    expect(result[0].status).toBe("FILLED");
    expect(result[0].netRealizedPnl).toBeUndefined();
  });
});
