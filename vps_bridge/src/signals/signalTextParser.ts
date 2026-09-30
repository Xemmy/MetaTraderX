import { isRecognizedInstrumentId, normalizeSymbolId } from "../utils/symbolMapper";
import {
  DEFAULT_KEYWORDS,
  DEFAULT_SYMBOL_KEYWORDS,
  KEYWORD_CATEGORIES,
  NEEDS_CONTEXT_KEYWORDS,
  NEGATION_WORDS,
  PIP_UNIT_WORDS,
  SHORT_MESSAGE_MAX_TOKENS,
  SHORT_MESSAGE_ONLY_KEYWORDS,
  normalizeSignalText,
  type KeywordBookExtras,
  type KeywordCategory,
} from "./signalKeywords";

/**
 * Keyword parser for Telegram signal messages (docs/TELEGRAM_SIGNALS_PLAN.md).
 * Turns ONE message into what it says -- a new signal, an SL/TP update, a
 * management action, or nothing -- using only the word list in
 * signalKeywords.ts and number extraction. No AI at this stage.
 *
 * It deliberately knows nothing about channels, earlier messages, prices or
 * accounts: stitching "SELL" + "gold" + "SL 2365" across messages, the
 * default symbol, the fallback SL and every execution gate belong to the
 * signal engine. What this file guarantees is narrower and testable: every
 * number it reports was literally in the message, attached to the word in
 * front of it, and a word with an everyday meaning ("close", "long", "باي")
 * never turns into a trade on its own.
 *
 * The SignalParser interface is the seam a later AI parser plugs into.
 */

export type SignalSide = "BUY" | "SELL";

export type SignalMessageKind =
  /** A direction word (with or without symbol/SL/TP). */
  | "NEW_SIGNAL"
  /** SL and/or TP numbers without a direction word -- belongs to an earlier signal. */
  | "UPDATE"
  /** Close / close part / move SL to entry, for an already-open trade. */
  | "MANAGE"
  | "CANCEL"
  /** "buy limit" and friends -- recognized, not executed at this stage. */
  | "PENDING_UNSUPPORTED"
  /** Both BUY and SELL, or several symbols, in one new-signal message. */
  | "AMBIGUOUS"
  /** "TP1 hit", "+50 pips" -- reported, no action. */
  | "INFO"
  | "NOISE";

/** A price, or a distance in pips when the message said so ("SL 30 pips"). */
export interface SignalLevel {
  value: number;
  unit: "PRICE" | "PIPS";
}

export type ManageAction = { type: "CLOSE" } | { type: "CLOSE_PARTIAL"; percent: number } | { type: "MOVE_SL_BE" };

export interface KeywordHit {
  category: KeywordCategory | "SYMBOL";
  /** The keyword as normalized (lowercase, Arabic unified), not the raw message text. */
  keyword: string;
  /** Canonical instrument id, for SYMBOL hits. */
  symbol?: string;
  /** False when a safety rule set the word aside -- see `notes` for which. */
  active: boolean;
}

export interface ParsedSignalMessage {
  kind: SignalMessageKind;
  side?: SignalSide;
  /** Canonical id (XAUUSD); the engine resolves it to the broker's spelling. Absent = use the channel default. */
  symbol?: string;
  /** Midpoint when the message gave a range ("2350-2355"). */
  entry?: number;
  sl?: SignalLevel;
  /** In message order, at most three. */
  tps: SignalLevel[];
  actions: ManageAction[];
  hits: KeywordHit[];
  /** Human-readable reasons for anything dropped or set aside -- shown in the app's feed. */
  notes: string[];
}

export interface SignalParser {
  parse(text: string): ParsedSignalMessage;
}

type HitCategory = KeywordCategory | "SYMBOL";

interface CompiledKeyword {
  category: HitCategory;
  keyword: string;
  symbol?: string;
  regex: RegExp;
}

interface Hit {
  category: HitCategory;
  keyword: string;
  symbol?: string;
  start: number;
  end: number;
}

interface NumberToken {
  value: number;
  start: number;
  end: number;
  unit: "PRICE" | "PIPS" | "PERCENT";
  /** Index into hits of the SL/TP/ENTRY/CLOSE word this number belongs to, if any. */
  owner?: number;
}

const MAX_TPS = 3;
const ARABIC_LETTER = /[؀-ۿ]/;
const WORD_CHAR = /[\p{L}\p{N}]/u;
const LETTER = /\p{L}/u;
const DIGIT = /\p{N}/u;

/** Categories whose following numbers belong to them ("SL 2365", "TP 2340/2330", "close 50%"). */
const NUMBER_OWNERS: ReadonlySet<HitCategory> = new Set(["SL", "TP", "ENTRY", "CLOSE", "CLOSE_PARTIAL"]);

/** SL/TP/entry words may be glued to their number ("sl2365"), so only a letter ends them. */
const DIGIT_MAY_FOLLOW: ReadonlySet<HitCategory> = new Set(["SL", "TP", "ENTRY"]);

const PIP_UNIT = new RegExp(
  `^\\s*(?:${PIP_UNIT_WORDS.map((w) => escapeRegex(normalizeSignalText(w))).join("|")})(?!\\p{L})`,
  "u"
);

export class KeywordSignalParser implements SignalParser {
  private readonly keywords: CompiledKeyword[];

  constructor(extras: KeywordBookExtras = {}) {
    this.keywords = compileKeywordBook(extras);
  }

  parse(text: string): ParsedSignalMessage {
    const norm = normalizeSignalText(text);
    const masked = new Uint8Array(norm.length);
    const notes: string[] = [];

    const hits = this.findHits(norm, masked);
    findInstrumentTokens(norm, masked, hits);
    hits.sort((a, b) => a.start - b.start);
    maskRatiosAndTimes(norm, masked);

    const numbers = findNumbers(norm, masked, hits);
    const tokenCount = norm.split(/\s+/).filter((t) => WORD_CHAR.test(t)).length;
    const isShort = tokenCount <= SHORT_MESSAGE_MAX_TOKENS;
    const hasPrice = numbers.some((n) => n.unit === "PRICE");

    // ---- which hits are allowed to count ----
    const active = hits.map((hit, i) => {
      if (SHORT_MESSAGE_ONLY_KEYWORDS.has(hit.keyword) && !isShort) {
        const hasOwnPercent = numbers.some((n) => n.owner === i && n.unit === "PERCENT");
        if (!hasOwnPercent) {
          notes.push(`"${hit.keyword}" ignored: only acted on in a short message`);
          return false;
        }
      }
      return true;
    });
    const symbolsPresent = hits.some((h, i) => h.category === "SYMBOL" && active[i]);
    hits.forEach((hit, i) => {
      if (!active[i] || (hit.category !== "BUY" && hit.category !== "SELL")) return;
      if (NEEDS_CONTEXT_KEYWORDS.has(hit.keyword) && !symbolsPresent && !hasPrice) {
        active[i] = false;
        notes.push(`"${hit.keyword}" ignored: needs a symbol or a price in the same message`);
        return;
      }
      if (isNegated(norm, hit.start)) {
        active[i] = false;
        notes.push(`"${hit.keyword}" ignored: negated`);
      }
    });
    const isActive = (category: HitCategory) => hits.some((h, i) => h.category === category && active[i]);

    // ---- levels ----
    const sl = pickStopLoss(hits, numbers);
    const tps = pickTakeProfits(hits, numbers, notes);
    const symbols = [...new Set(hits.filter((h, i) => h.category === "SYMBOL" && active[i]).map((h) => h.symbol!))];

    const base: ParsedSignalMessage = {
      kind: "NOISE",
      tps,
      actions: [],
      hits: hits.map((h, i) => ({ category: h.category, keyword: h.keyword, symbol: h.symbol, active: active[i] })),
      notes,
    };
    if (sl) base.sl = sl;
    if (symbols.length === 1) base.symbol = symbols[0];

    // ---- kind, by priority: cancel > manage > pending > new signal > update > info ----
    if (isActive("CANCEL")) return { ...base, kind: "CANCEL" };

    const actions = pickActions(hits, active, numbers);
    if (actions.length > 0) return { ...base, kind: "MANAGE", actions };

    const pendingIndex = hits.findIndex((h, i) => h.category === "PENDING" && active[i]);
    if (pendingIndex >= 0) {
      const pendingSide = sideOfPendingKeyword(hits[pendingIndex].keyword);
      notes.push("pending (limit/stop) orders are not supported yet");
      const result: ParsedSignalMessage = { ...base, kind: "PENDING_UNSUPPORTED" };
      if (pendingSide) result.side = pendingSide;
      return result;
    }

    const sides = new Set<SignalSide>();
    if (isActive("BUY")) sides.add("BUY");
    if (isActive("SELL")) sides.add("SELL");
    if (sides.size === 2) {
      notes.push("both BUY and SELL in one message");
      return { ...base, kind: "AMBIGUOUS" };
    }
    if (sides.size === 1) {
      if (symbols.length > 1) {
        notes.push(`several symbols in one message: ${symbols.join(", ")}`);
        return { ...base, kind: "AMBIGUOUS" };
      }
      const side = [...sides][0];
      const signal: ParsedSignalMessage = { ...base, kind: "NEW_SIGNAL", side };
      const entry = pickEntry(norm, hits, active, numbers);
      if (entry !== undefined) signal.entry = entry;
      return checkGeometry(signal);
    }

    if (sl || tps.length > 0) {
      const update: ParsedSignalMessage = { ...base, kind: "UPDATE" };
      const entry = pickEntry(norm, hits, active, numbers);
      if (entry !== undefined) update.entry = entry;
      return update;
    }
    if (isActive("INFO")) return { ...base, kind: "INFO" };
    return base;
  }

  /**
   * Longest keyword first, and a matched span is masked so a shorter word
   * inside it can't match again: "move sl to entry" is one MOVE_SL_BE, not an
   * SL plus an ENTRY; "buy limit" is PENDING, not BUY; "tp1 hit" is INFO,
   * not a TP.
   */
  private findHits(norm: string, masked: Uint8Array): Hit[] {
    const hits: Hit[] = [];
    for (const kw of this.keywords) {
      for (const match of norm.matchAll(kw.regex)) {
        const start = match.index ?? 0;
        const end = start + match[0].length;
        if (isMasked(masked, start, end)) continue;
        masked.fill(1, start, end);
        hits.push({ category: kw.category, keyword: kw.keyword, symbol: kw.symbol, start, end });
      }
    }
    return hits;
  }
}

/** Default word list only -- the engine builds its own with the trader's extras. */
export const defaultSignalParser = new KeywordSignalParser();

export function parseSignalText(text: string): ParsedSignalMessage {
  return defaultSignalParser.parse(text);
}

// ---------------------------------------------------------------------------
// Compiling the word list
// ---------------------------------------------------------------------------

function compileKeywordBook(extras: KeywordBookExtras): CompiledKeyword[] {
  const seen = new Set<string>();
  const compiled: CompiledKeyword[] = [];
  const add = (raw: string, category: HitCategory, symbol?: string) => {
    const kw = compileKeyword(raw, category, symbol);
    if (!kw || seen.has(kw.keyword)) return;
    seen.add(kw.keyword);
    compiled.push(kw);
  };

  for (const category of KEYWORD_CATEGORIES) {
    for (const word of DEFAULT_KEYWORDS[category]) add(word, category);
  }
  for (const [symbol, words] of Object.entries(DEFAULT_SYMBOL_KEYWORDS)) {
    for (const word of words) add(word, "SYMBOL", symbol);
  }
  // Extras after the defaults: a trader's word can never silently move a
  // built-in one to another category.
  for (const category of KEYWORD_CATEGORIES) {
    for (const word of extras.categories?.[category] ?? []) add(word, category);
  }
  for (const [rawSymbol, words] of Object.entries(extras.symbols ?? {})) {
    const symbol = normalizeSymbolId(rawSymbol);
    if (!symbol) continue;
    for (const word of words) add(word, "SYMBOL", symbol);
  }

  return compiled.sort((a, b) => b.keyword.length - a.keyword.length);
}

/**
 * One keyword -> one regex over normalized text:
 *   - words separated by any whitespace
 *   - not glued to a neighbouring letter/digit ("gold" never matches "golden")
 *   - Arabic words may carry the prefixes و/ف/ب/ك/ل and the article
 *     ("والذهب", "بالذهب", "للذهب"). Two-letter stems ("ين", "بع") take no
 *     prefix, or "بين" ("between") would read as the yen.
 */
function compileKeyword(raw: string, category: HitCategory, symbol?: string): CompiledKeyword | null {
  const keyword = normalizeSignalText(raw).replace(/\s+/g, " ");
  if (keyword.length === 0) return null;

  const words = keyword.split(" ");
  let first = words[0];
  let prefix = "";
  if (ARABIC_LETTER.test(first[0])) {
    const hasArticle = first.startsWith("ال") && first.length > 2;
    const stem = hasArticle ? first.slice(2) : first;
    if (stem.length >= 3) {
      prefix = "[وف]?(?:لل|[بك]?ال|[بكل])?";
      first = stem;
    } else if (hasArticle) {
      prefix = "[وف]?(?:لل|[بك]?ال)";
      first = stem;
    }
  }
  const body = [first, ...words.slice(1)].map(escapeRegex).join("\\s+");

  const lead = WORD_CHAR.test(keyword[0]) ? "(?<![\\p{L}\\p{N}_])" : "";
  const lastChar = keyword[keyword.length - 1];
  let trail = "";
  if (DIGIT.test(lastChar)) trail = "(?![\\p{L}\\p{N}])";
  else if (WORD_CHAR.test(lastChar)) trail = DIGIT_MAY_FOLLOW.has(category) ? "(?!\\p{L})" : "(?![\\p{L}\\p{N}])";

  return { category, keyword, symbol, regex: new RegExp(lead + prefix + body + trail, "gu") };
}

function escapeRegex(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&");
}

// ---------------------------------------------------------------------------
// Scanning a message
// ---------------------------------------------------------------------------

function isMasked(masked: Uint8Array, start: number, end: number): boolean {
  for (let i = start; i < end; i++) if (masked[i]) return true;
  return false;
}

/**
 * Instruments written by their own name rather than a nickname -- "EURJPY",
 * "eur/jpy", "XAUUSD.m" -- accepted only when utils/symbolMapper.ts
 * recognizes the result as a real instrument, so an ordinary word is never
 * mistaken for one.
 */
function findInstrumentTokens(norm: string, masked: Uint8Array, hits: Hit[]): void {
  for (const match of norm.matchAll(/(?<![\p{L}\p{N}])[a-z][a-z0-9./#_]{4,11}(?![\p{L}\p{N}])/gu)) {
    const start = match.index ?? 0;
    const end = start + match[0].length;
    if (isMasked(masked, start, end)) continue;
    const canonical = normalizeSymbolId(match[0].replace("/", ""));
    if (!isRecognizedInstrumentId(canonical)) continue;
    masked.fill(1, start, end);
    hits.push({ category: "SYMBOL", keyword: match[0], symbol: canonical, start, end });
  }
}

/** "RR 1:2" and "10:30" are not prices. */
function maskRatiosAndTimes(norm: string, masked: Uint8Array): void {
  for (const match of norm.matchAll(/(?<![\d.])\d+\s?:\s?\d+(?![\d.])/g)) {
    const start = match.index ?? 0;
    const end = start + match[0].length;
    if (!isMasked(masked, start, end)) masked.fill(1, start, end);
  }
}

/**
 * Every number in the message, tagged with its unit and with the SL/TP/
 * ENTRY/CLOSE word it belongs to: the word immediately before it on the same
 * line. A number glued to an unrelated word ("m5", "h1") is not a number.
 */
function findNumbers(norm: string, masked: Uint8Array, hits: Hit[]): NumberToken[] {
  const numbers: NumberToken[] = [];
  for (const match of norm.matchAll(/\d+(?:\.\d+)?/g)) {
    const start = match.index ?? 0;
    const end = start + match[0].length;
    if (isMasked(masked, start, end)) continue;
    const prev = start > 0 ? norm[start - 1] : "";
    if (prev && LETTER.test(prev) && !masked[start - 1]) continue;

    const after = norm.slice(end);
    const unit: NumberToken["unit"] = /^\s*%/.test(after) ? "PERCENT" : PIP_UNIT.test(after) ? "PIPS" : "PRICE";

    let owner: number | undefined;
    for (let i = hits.length - 1; i >= 0; i--) {
      if (hits[i].end > start) continue;
      if (norm.slice(hits[i].end, start).includes("\n")) break;
      // The nearest word before the number decides; an INFO word ("pips")
      // is skipped so "SL 30 pips 2365" still reads as the SL line.
      if (hits[i].category === "INFO") continue;
      if (NUMBER_OWNERS.has(hits[i].category)) owner = i;
      break;
    }
    const token: NumberToken = { value: Number(match[0]), start, end, unit };
    if (owner !== undefined) token.owner = owner;
    numbers.push(token);
  }
  return numbers;
}

function isNegated(norm: string, start: number): boolean {
  const before = norm
    .slice(0, start)
    .split(/\s+/)
    .map((t) => t.replace(/[^\p{L}\p{N}']/gu, ""))
    .filter(Boolean)
    .slice(-2);
  return before.some((t) => NEGATION_WORDS.has(t));
}

function sideOfPendingKeyword(keyword: string): SignalSide | undefined {
  if (keyword.includes("buy") || keyword.includes("شراء")) return "BUY";
  if (keyword.includes("sell") || keyword.includes("بيع")) return "SELL";
  return undefined;
}

// ---------------------------------------------------------------------------
// Turning numbers into levels
// ---------------------------------------------------------------------------

/** A word's own prices win; a pip distance is used only when it gave no price ("SL 30 pips"). */
function levelsOf(numbers: NumberToken[], owner: number): SignalLevel[] {
  const own = numbers.filter((n) => n.owner === owner);
  const prices = own.filter((n) => n.unit === "PRICE").map((n) => ({ value: n.value, unit: "PRICE" as const }));
  if (prices.length > 0) return prices;
  return own.filter((n) => n.unit === "PIPS").map((n) => ({ value: n.value, unit: "PIPS" as const }));
}

function pickStopLoss(hits: Hit[], numbers: NumberToken[]): SignalLevel | undefined {
  for (let i = 0; i < hits.length; i++) {
    if (hits[i].category !== "SL") continue;
    const levels = levelsOf(numbers, i).filter((l) => l.value > 0);
    if (levels.length > 0) return levels[0];
  }
  return undefined;
}

function pickTakeProfits(hits: Hit[], numbers: NumberToken[], notes: string[]): SignalLevel[] {
  const tps: SignalLevel[] = [];
  for (let i = 0; i < hits.length; i++) {
    if (hits[i].category !== "TP") continue;
    tps.push(...levelsOf(numbers, i).filter((l) => l.value > 0));
  }
  if (tps.length > MAX_TPS) {
    notes.push(`${tps.length} targets given, only the first ${MAX_TPS} are used`);
    return tps.slice(0, MAX_TPS);
  }
  return tps;
}

/**
 * Explicit entry words first ("entry 2350", "@ 2350-2355"). Otherwise a bare
 * price on the direction/symbol line ("SELL GOLD 2350"). A range means its
 * midpoint. Numbers on other lines are never guessed at: a date or a
 * running-profit figure is not an entry.
 */
function pickEntry(norm: string, hits: Hit[], active: boolean[], numbers: NumberToken[]): number | undefined {
  for (let i = 0; i < hits.length; i++) {
    if (hits[i].category !== "ENTRY") continue;
    const own = numbers.filter((n) => n.owner === i && n.unit === "PRICE");
    const entry = rangeOrFirst(norm, own);
    if (entry !== undefined) return entry;
  }

  const anchorLines = new Set(
    hits
      .filter((h, i) => active[i] && (h.category === "BUY" || h.category === "SELL" || h.category === "SYMBOL"))
      .map((h) => lineOf(norm, h.start))
  );
  const free = numbers.filter((n) => n.owner === undefined && n.unit === "PRICE" && anchorLines.has(lineOf(norm, n.start)));
  return rangeOrFirst(norm, free);
}

function rangeOrFirst(norm: string, candidates: NumberToken[]): number | undefined {
  if (candidates.length === 0) return undefined;
  const [first, second] = candidates;
  if (second && /^\s*(?:[-/~]|to|الي)\s*$/u.test(norm.slice(first.end, second.start))) {
    return roundPrice((first.value + second.value) / 2);
  }
  return first.value;
}

function lineOf(norm: string, index: number): number {
  let line = 0;
  for (let i = 0; i < index; i++) if (norm[i] === "\n") line++;
  return line;
}

function roundPrice(value: number): number {
  return Math.round(value * 1e8) / 1e8;
}

function pickActions(hits: Hit[], active: boolean[], numbers: NumberToken[]): ManageAction[] {
  const percentFor = (i: number) => numbers.find((n) => n.owner === i && n.unit === "PERCENT" && n.value > 0 && n.value < 100)?.value;

  let close = false;
  let partial: number | undefined;
  let breakeven = false;
  hits.forEach((hit, i) => {
    if (!active[i]) return;
    if (hit.category === "CLOSE") {
      const percent = percentFor(i);
      if (percent !== undefined) partial = percent;
      else close = true;
    } else if (hit.category === "CLOSE_PARTIAL") {
      partial = percentFor(i) ?? partial ?? 50;
    } else if (hit.category === "MOVE_SL_BE") {
      breakeven = true;
    }
  });

  // A full close makes anything else in the same message moot.
  if (close) return [{ type: "CLOSE" }];
  const actions: ManageAction[] = [];
  if (partial !== undefined) actions.push({ type: "CLOSE_PARTIAL", percent: partial });
  if (breakeven) actions.push({ type: "MOVE_SL_BE" });
  return actions;
}

/**
 * With an entry known, an SL or TP on the wrong side of it is a misread, not
 * a signal: it is dropped (a missing SL falls back to the channel's distance)
 * rather than sent to MT5. Pip distances have no side and are left alone.
 */
function checkGeometry(signal: ParsedSignalMessage): ParsedSignalMessage {
  const { side, entry, sl } = signal;
  if (!side || entry === undefined) return signal;
  const isBuy = side === "BUY";

  if (sl?.unit === "PRICE" && (isBuy ? sl.value >= entry : sl.value <= entry)) {
    signal.notes.push(`SL ${sl.value} is on the wrong side of entry ${entry} for a ${side} -- ignored`);
    delete signal.sl;
  }
  const kept = signal.tps.filter((tp) => tp.unit !== "PRICE" || (isBuy ? tp.value > entry : tp.value < entry));
  if (kept.length !== signal.tps.length) {
    signal.notes.push(`${signal.tps.length - kept.length} target(s) on the wrong side of entry ${entry} -- ignored`);
    signal.tps = kept;
  }
  return signal;
}
