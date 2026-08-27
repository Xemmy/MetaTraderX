import * as fs from "fs";
import * as path from "path";
import { config } from "../config";

/**
 * Minimal trade journal -- vps_bridge's only durable state.
 *
 * risk/gridRiskGuard.ts's DailyRealizedLossTracker documents, as the
 * explicit rationale for being purely in-memory, that "the bridge is not a
 * durable trade-history store, so a restart resets the window." That was a
 * deliberate design stance, not an oversight. This is a conscious, narrowly
 * scoped reversal of it -- one append-only log, nothing else -- kept
 * separate from every other in-memory cache in wsServer.ts.
 *
 * One line of JSON per fill/close, appended to
 * `<config.tradeJournal.dir>/<accountId>.jsonl`. Plain `fs.appendFileSync`,
 * no batching, no database dependency: this project has zero DB
 * dependencies today and a Windows-only deploy script with no guaranteed
 * native build toolchain (scripts/setup-windows.ps1) -- a native module
 * (e.g. better-sqlite3) risks breaking `npm install` on a fresh box. An
 * append-only JSON-lines file is dependency-free, crash-safe (one
 * `fs.appendFileSync` per event), and human-readable.
 *
 * `TradeUpdatePayload` (schemas/types.ts) carries no `symbol` field, so the
 * caller resolves it from the last cached BASKET_STATUS positions snapshot
 * (wsServer.ts's `lastBasketPositionsByAccount`) and passes it in already
 * resolved -- this class only ever writes what it's handed.
 */

export type TradeJournalStatus = "FILLED" | "CLOSED";

export interface TradeJournalEntry {
  accountId: string;
  ticket: number;
  orderId: string;
  /** "UNKNOWN" when the ticket wasn't found in the last cached BASKET_STATUS positions snapshot -- flagged, never silently dropped or guessed. */
  symbol: string;
  status: TradeJournalStatus;
  price?: number;
  volume?: number;
  profit?: number;
  commission?: number;
  swap?: number;
  /** profit + commission + swap on a CLOSED entry, same accounting DailyRealizedLossTracker uses; absent on FILLED. */
  netRealizedPnl?: number;
  timestamp: number;
  tranche?: string;
}

export interface TradeJournalFilter {
  symbol?: string;
  since?: number;
  limit?: number;
}

const DEFAULT_LIMIT = 200;
const MAX_LIMIT = 1000;

export class TradeJournal {
  private readonly enabled: boolean;
  private readonly dir: string;

  constructor(options?: { enabled?: boolean; dir?: string }) {
    this.enabled = options?.enabled ?? config.tradeJournal.enabled;
    this.dir = options?.dir ?? config.tradeJournal.dir;
  }

  private filePath(accountId: string): string {
    // accountId is always a bridge-trusted, EA-originated login/handshake
    // value (never raw app input) by the time it reaches here -- same trust
    // boundary every other accountId-keyed cache in wsServer.ts relies on --
    // but path.basename strips any separator characters defensively anyway
    // before it becomes a filename.
    return path.join(this.dir, `${path.basename(accountId)}.jsonl`);
  }

  record(accountId: string, entry: TradeJournalEntry): void {
    if (!this.enabled) return;
    try {
      fs.mkdirSync(this.dir, { recursive: true });
      fs.appendFileSync(this.filePath(accountId), JSON.stringify(entry) + "\n");
    } catch {
      // Fail open: a journal write failure (disk full, permissions) must
      // never interrupt trade handling, the same stance every risk guard in
      // this codebase already takes on missing/bad data.
    }
  }

  read(accountId: string, filter: TradeJournalFilter = {}): TradeJournalEntry[] {
    let raw: string;
    try {
      raw = fs.readFileSync(this.filePath(accountId), "utf8");
    } catch {
      return [];
    }
    const limit = Math.min(filter.limit ?? DEFAULT_LIMIT, MAX_LIMIT);
    const entries: TradeJournalEntry[] = [];
    for (const line of raw.split("\n")) {
      if (line.trim().length === 0) continue;
      let parsed: TradeJournalEntry;
      try {
        parsed = JSON.parse(line) as TradeJournalEntry;
      } catch {
        // A malformed trailing line from a crash mid-append is expected,
        // not exceptional -- skip it rather than failing the whole read.
        continue;
      }
      if (filter.symbol && parsed.symbol !== filter.symbol) continue;
      if (filter.since !== undefined && parsed.timestamp < filter.since) continue;
      entries.push(parsed);
    }
    entries.reverse(); // newest-first
    return entries.slice(0, limit);
  }
}
