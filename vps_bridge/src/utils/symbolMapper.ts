import { createLogger } from "../logger";

const logger = createLogger("symbols");

/**
 * Dynamic Symbol Synchronization (CLAUDE.md "Account Profiling"): brokers
 * ship the same instrument under wildly different names -- plain `XAUUSD`,
 * Exness `XAUUSDm`, JustMarkets `XAUUSDpro`, IC Markets `XAUUSD.a`, and a
 * good number of them simply call it `GOLD`. The app should let the trader
 * pick "XAUUSD" once and have the command land on whatever the *connected*
 * terminal actually calls it.
 *
 * This module is the mapping half of that: [normalizeSymbolId] reduces any
 * broker-specific name to a canonical id, and [SymbolCatalog] holds the
 * Market Watch list each EA exported (MARKET_WATCH_SYMBOLS, see
 * mt5_ea/BridgeEA.mq5's SendMarketWatchSymbols) so a canonical id can be
 * resolved back to that terminal's exact spelling.
 *
 * Nothing here ever invents a symbol: resolution that can't find a
 * confident match returns the requested string untouched, leaving the EA to
 * do exactly what it did before this existed (SymbolSelect and fail loudly
 * on a genuinely unknown symbol). Guessing wrong would mean trading the
 * wrong instrument, so every rule below is deliberately conservative.
 */

/** ISO-ish currency/metal codes that can appear on either side of a 6-character FX-style pair. */
const CURRENCY_CODES = new Set([
  "AUD",
  "CAD",
  "CHF",
  "CNH",
  "CZK",
  "DKK",
  "EUR",
  "GBP",
  "HKD",
  "HUF",
  "ILS",
  "JPY",
  "MXN",
  "NOK",
  "NZD",
  "PLN",
  "RUB",
  "SEK",
  "SGD",
  "THB",
  "TRY",
  "USD",
  "ZAR",
  // Metals quoted exactly like currencies (XAU/USD, XAG/EUR, ...).
  "XAG",
  "XAU",
  "XPD",
  "XPT",
]);

/**
 * Non-FX instrument roots (indices, energy, crypto) that brokers decorate
 * with the same suffixes they use on FX pairs -- `US30.cash`, `NAS100m`,
 * `USOILpro`. Kept explicit rather than pattern-matched: a bare
 * "strip trailing letters" rule would happily turn `PLATINUM` into `PLAT`.
 */
const INSTRUMENT_ROOTS = new Set([
  // Indices
  "AUS200",
  "EU50",
  "FRA40",
  "GER30",
  "GER40",
  "HK50",
  "JP225",
  "NAS100",
  "SPX500",
  "UK100",
  "US30",
  "US100",
  "US500",
  "US2000",
  "USTEC",
  // Energy / softs
  "BRENT",
  "NGAS",
  "UKOIL",
  "USOIL",
  "WTI",
  "XBRUSD",
  "XNGUSD",
  "XTIUSD",
  // Crypto
  "ADAUSD",
  "BCHUSD",
  "BTCUSD",
  "DOGEUSD",
  "DOTUSD",
  "ETHUSD",
  "LTCUSD",
  "SOLUSD",
  "XRPUSD",
]);

/**
 * Broker-specific names for an instrument that shares no textual root with
 * its canonical id, so no amount of suffix-stripping would connect them.
 * Applied after suffixes are stripped, so `GOLD.m` and `GOLDpro` both land
 * on `XAUUSD` too.
 */
const NAME_ALIASES: Readonly<Record<string, string>> = {
  GOLD: "XAUUSD",
  GOLDSPOT: "XAUUSD",
  SPOTGOLD: "XAUUSD",
  SILVER: "XAGUSD",
  SILVERSPOT: "XAGUSD",
  SPOTSILVER: "XAGUSD",
  PLATINUM: "XPTUSD",
  PALLADIUM: "XPDUSD",
  OIL: "USOIL",
  CRUDE: "USOIL",
  CRUDEOIL: "USOIL",
  WTI: "USOIL",
  XTIUSD: "USOIL",
  XBRUSD: "UKOIL",
  BRENT: "UKOIL",
  NATGAS: "NGAS",
  XNGUSD: "NGAS",
  DOW: "US30",
  DJ30: "US30",
  WALLSTREET: "US30",
  NASDAQ: "NAS100",
  USTEC: "NAS100",
  US100: "NAS100",
  SP500: "US500",
  SPX500: "US500",
  DAX: "GER40",
  GER30: "GER40",
  FTSE100: "UK100",
  NIKKEI: "JP225",
  BITCOIN: "BTCUSD",
  ETHEREUM: "ETHUSD",
};

/**
 * Delimiter-introduced broker suffixes: `.m`, `.a`, `.raw`, `_i`, `-ECN`,
 * `#`, `.cash`, ... Only the trailing group is removed, and only when it's
 * short enough to be a marker rather than a meaningful part of the name.
 */
const DELIMITED_SUFFIX = /[._\-#][A-Z0-9]{0,6}$/;

/** Leading markers a few brokers use, e.g. `#AAPL`, `_EURUSD`. */
const LEADING_MARKER = /^[#._]+/;

/**
 * Undelimited alphabetic suffixes (Exness `XAUUSDm`, JustMarkets
 * `EURUSDpro`, various `...micro`/`...ecn`/`...c`). Stripped ONLY when what
 * remains is itself a recognizable instrument -- see [stripUndelimitedSuffix].
 */
const MAX_UNDELIMITED_SUFFIX_LEN = 5;

/**
 * Reduces a broker-specific symbol name to a canonical, broker-independent
 * id (`XAUUSDm` / `XAUUSD.a` / `GOLD` -> `XAUUSD`). Returns the uppercased
 * input unchanged when it doesn't look like anything recognizable -- an
 * unknown symbol is still a perfectly valid id, it just maps only to itself.
 */
export function normalizeSymbolId(raw: string): string {
  const upper = raw.trim().toUpperCase().replace(LEADING_MARKER, "");
  if (upper.length === 0) return "";

  const delimiterStripped = stripDelimitedSuffix(upper);
  const aliasedEarly = NAME_ALIASES[delimiterStripped];
  if (aliasedEarly) return aliasedEarly;

  if (isRecognizedRoot(delimiterStripped)) return delimiterStripped;

  const core = stripUndelimitedSuffix(delimiterStripped);
  return NAME_ALIASES[core] ?? core;
}

/**
 * `XAUUSD.m` -> `XAUUSD`. Left alone when removing the group would leave
 * nothing meaningful behind (a name that is *all* suffix isn't a suffix).
 */
function stripDelimitedSuffix(upper: string): string {
  const stripped = upper.replace(DELIMITED_SUFFIX, "");
  return stripped.length >= 3 ? stripped : upper;
}

/**
 * `XAUUSDM` -> `XAUUSD`, `EURUSDPRO` -> `EURUSD`, but `PLATINUM` -> unchanged.
 * Walks progressively longer trailing slices off and keeps the first cut
 * whose remainder is a recognized instrument, so nothing is ever stripped on
 * the strength of "it looked like a suffix" alone.
 */
function stripUndelimitedSuffix(upper: string): string {
  for (let cut = 1; cut <= MAX_UNDELIMITED_SUFFIX_LEN && upper.length - cut >= 3; cut++) {
    const candidate = upper.slice(0, upper.length - cut);
    if (isRecognizedRoot(candidate) || NAME_ALIASES[candidate]) return candidate;
  }
  return upper;
}

/**
 * Whether an already-normalized id names a real instrument rather than an
 * arbitrary word. Exported for the Telegram signal parser
 * (signals/signalTextParser.ts), which must tell "EURJPY" in a message apart
 * from any other six-letter token before treating it as a symbol.
 */
export function isRecognizedInstrumentId(canonical: string): boolean {
  return isRecognizedRoot(canonical);
}

/** A 6-character pair of known currency/metal codes, or an explicitly listed non-FX root. */
function isRecognizedRoot(value: string): boolean {
  if (INSTRUMENT_ROOTS.has(value)) return true;
  return value.length === 6 && CURRENCY_CODES.has(value.slice(0, 3)) && CURRENCY_CODES.has(value.slice(3));
}

/** One Market Watch entry as the app's symbol picker sees it. */
export interface BrokerSymbol {
  /** Exactly what the terminal calls it -- what actually goes on the wire to MT5. */
  broker: string;
  /** Its broker-independent id, for matching against what the trader picked. */
  canonical: string;
}

/**
 * Per-terminal Market Watch registry, populated from each EA's
 * MARKET_WATCH_SYMBOLS export and consulted whenever a command's symbol
 * needs translating into that terminal's own spelling.
 */
export class SymbolCatalog {
  private readonly byAccount = new Map<string, BrokerSymbol[]>();

  /** Replaces the cached list for one terminal (each export is a full snapshot, never a delta). */
  setSymbols(accountId: string, symbols: readonly string[]): void {
    const seen = new Set<string>();
    const entries: BrokerSymbol[] = [];
    for (const raw of symbols) {
      if (typeof raw !== "string") continue;
      const broker = raw.trim();
      if (broker.length === 0 || seen.has(broker)) continue;
      seen.add(broker);
      entries.push({ broker, canonical: normalizeSymbolId(broker) });
    }
    this.byAccount.set(accountId, entries);
    logger.info("Cached Market Watch symbols", { accountId, count: entries.length });
  }

  /** Cached entries for one terminal, empty when it hasn't exported its Market Watch yet. */
  list(accountId: string): BrokerSymbol[] {
    return this.byAccount.get(accountId) ?? [];
  }

  hasCatalog(accountId: string): boolean {
    return this.byAccount.has(accountId);
  }

  /** account_ids that have exported a Market Watch at least once. */
  accountIds(): string[] {
    return [...this.byAccount.keys()];
  }

  clear(accountId: string): void {
    this.byAccount.delete(accountId);
  }

  /**
   * Translates `requested` into the exact symbol `accountId`'s terminal
   * uses. Returns `requested` untouched -- never a guess -- when the
   * terminal has no catalog yet or nothing in it matches.
   *
   * An exact Market Watch hit always wins: if the trader (or an older app
   * build) already sent the broker's own spelling, this must be a no-op, so
   * a canonical alias can never talk a correctly-addressed order onto a
   * different instrument.
   */
  resolve(accountId: string | undefined, requested: string): string {
    if (!accountId) return requested;
    const entries = this.byAccount.get(accountId);
    if (!entries || entries.length === 0) return requested;

    const wanted = requested.trim();
    if (entries.some((e) => e.broker === wanted)) return wanted;

    // Case-insensitive exact hit next -- still the same instrument, just
    // typed with different casing than the terminal spells it.
    const caseInsensitive = entries.find((e) => e.broker.toUpperCase() === wanted.toUpperCase());
    if (caseInsensitive) return caseInsensitive.broker;

    const canonical = normalizeSymbolId(wanted);
    if (canonical.length === 0) return requested;

    const candidates = entries.filter((e) => e.canonical === canonical);
    if (candidates.length === 0) return requested;

    // Several suffixed variants of one instrument can coexist in a single
    // Market Watch (`XAUUSD` alongside `XAUUSD.raw`). Pick the plainest
    // spelling -- shortest, then lexicographic -- so the choice is stable
    // across restarts rather than dependent on Market Watch ordering.
    const [match] = candidates.sort((a, b) => a.broker.length - b.broker.length || a.broker.localeCompare(b.broker));
    if (match.broker !== wanted) {
      logger.info("Mapped symbol to broker spelling", { accountId, requested: wanted, resolved: match.broker });
    }
    return match.broker;
  }

  /**
   * Whether `requested` is something `accountId`'s terminal can actually
   * trade, as far as its exported catalogue can tell. Unlike [resolve] this
   * never lets an unmatched symbol slide through silently:
   *   - "no-catalog": nothing exported yet, so nothing can be verified.
   *   - "no-match":   a catalogue exists and has no exact, case-insensitive or
   *                   canonical match -- the EA's SymbolSelect would fail.
   *   - "ok":         `symbol` is the terminal's own spelling.
   */
  diagnose(
    accountId: string | undefined,
    requested: string
  ): { status: "ok" | "no-catalog" | "no-match"; symbol: string; sample: string[] } {
    const entries = accountId ? this.byAccount.get(accountId) : undefined;
    if (!entries || entries.length === 0) return { status: "no-catalog", symbol: requested, sample: [] };
    if (this.isAvailable(accountId, requested)) {
      return { status: "ok", symbol: this.resolve(accountId, requested), sample: [] };
    }
    const canonical = normalizeSymbolId(requested);
    const sample = entries
      .filter((e) => canonical.length > 0 && (e.canonical.startsWith(canonical.slice(0, 3)) || e.broker.toUpperCase().includes(canonical.slice(0, 3))))
      .slice(0, 5)
      .map((e) => e.broker);
    return { status: "no-match", symbol: requested, sample };
  }

  /** Whether `symbol` (in any spelling) exists on `accountId`'s terminal -- backs the picker's live "exists on this broker" badge. */
  isAvailable(accountId: string | undefined, symbol: string): boolean {
    if (!accountId) return false;
    const entries = this.byAccount.get(accountId);
    if (!entries || entries.length === 0) return false;
    const wanted = symbol.trim();
    if (entries.some((e) => e.broker.toUpperCase() === wanted.toUpperCase())) return true;
    const canonical = normalizeSymbolId(wanted);
    return canonical.length > 0 && entries.some((e) => e.canonical === canonical);
  }
}

/**
 * Process-wide catalog shared by wsServer (which fills it from EA exports
 * and answers GET_AVAILABLE_SYMBOLS out of it) and relay (which resolves
 * each command's symbol against the terminal it's actually being delivered
 * to -- including per-terminal during a Trade Copier broadcast, where one
 * app-side symbol can legitimately need a different spelling per account).
 */
export const symbolCatalog = new SymbolCatalog();

/**
 * Payload types with a TOP-LEVEL `symbol` that should be broker-resolved
 * before delivery. This must stay in step with the schemas: every inbound
 * schema in ../schemas declaring a top-level `symbol` property belongs here
 * unless there is a stated reason otherwise (SUBSCRIBE_SYMBOLS is the one
 * such exception, and says why in its types.ts doc comment -- its `symbols`
 * are already broker-native, so there is no canonical id to resolve).
 * `test/symbolMapper.test.ts` asserts that correspondence, because a type
 * omitted here fails in the worst possible way: the command validates, the
 * bridge ACKs `delivered: true`, and the EA matches nothing.
 *
 * Q_ASSISTANT is deliberately absent: its symbols live inside
 * `context.positions[]`/`context.exposure[]`, not at the top level, so
 * [withResolvedSymbol] would not reach them anyway. They are the app's own
 * broker-native readings being quoted back for an LLM prompt, not an
 * instruction to address.
 */
export const SYMBOL_BEARING_TYPES = new Set([
  // Forwarded to the EA -- an unresolved symbol here matches no instrument
  // on a suffixed-symbol broker while still ACKing green.
  "EXECUTE_ORDER",
  "DEPLOY_STRATEGY_X",
  "DEPLOY_STRATEGY_Z_VWAP",
  "DEPLOY_STRATEGY_N_NIGHT_SCALP",
  "DEPLOY_STRATEGY_S_SWING",
  "DEPLOY_MAX_LOT_LADDER",
  "DEPLOY_TRADE_ZONE",
  "SET_SYMBOL_BREAKEVEN_CLOSE",
  "SET_SYMBOL_BREAKEVEN_LOCK",
  "REQUEST_STRUCTURE_ANALYSIS",
  // Forwarded, but its `symbol` is informational only (ProfitCycle.mqh reads
  // the real one off the target position). Resolved anyway so the value the
  // EA echoes back on PROFIT_CYCLE_STATUS is the terminal's own spelling
  // rather than the app's canonical id.
  "START_PROFIT_CYCLE",
  // Answered by the bridge from its own caches rather than forwarded. Those
  // caches are keyed by whatever the EA reported, and the comparison in
  // analysis/strategyRecommender.ts's symbolsMatch is an exact (if
  // case-insensitive) one -- so without resolution a canonical "XAUUSD"
  // never matches a cached "XAUUSDm" and the reply is a permanent
  // "no data for XAUUSD yet".
  "GET_REGIME_SNAPSHOT",
  "GET_STRUCTURE_SNAPSHOT",
  // Same reasoning as the two immediately above: the trade journal
  // (persistence/tradeJournal.ts) stores entries under whatever symbol the
  // EA itself reported in BASKET_STATUS -- the broker's own spelling -- so
  // an unresolved canonical filter would silently match nothing.
  "GET_TRADE_HISTORY",
]);

/**
 * Returns `payload` with its `symbol` field resolved to `accountId`'s
 * spelling, or the original object when this message type carries no
 * symbol, the payload isn't shaped as expected, or nothing needed changing.
 * Never mutates the input -- the same payload object is fanned out to every
 * terminal during a broadcast, each needing its own resolution.
 */
export function withResolvedSymbol(type: string, payload: unknown, accountId: string | undefined): unknown {
  if (!SYMBOL_BEARING_TYPES.has(type)) return payload;
  if (typeof payload !== "object" || payload === null) return payload;
  const record = payload as Record<string, unknown>;
  if (typeof record.symbol !== "string") return payload;

  const resolved = symbolCatalog.resolve(accountId, record.symbol);
  if (resolved === record.symbol) return payload;
  return { ...record, symbol: resolved };
}
