/**
 * The Telegram signal copier's vocabulary (docs/TELEGRAM_SIGNALS_PLAN.md,
 * "The word list"). Plain data on purpose: this stage parses signals with
 * keywords and number extraction only -- no AI -- so this file IS the
 * parser's understanding of English and Arabic. Adding a word is a data
 * change, never a code change, and the trader can layer their own extra
 * words on top per category (KeywordBookExtras) without touching these.
 *
 * Words are written here in their natural spelling (hamza, taa marbuta,
 * "الآن") and normalized at compile time with the same normalizeSignalText
 * the message goes through, so both sides always agree on the spelling.
 */

export type KeywordCategory =
  | "BUY"
  | "SELL"
  /** Limit/stop entries. Recognized so "buy limit" is never read as a market BUY -- skipped at this stage. */
  | "PENDING"
  | "SL"
  | "TP"
  | "ENTRY"
  | "CLOSE"
  | "CLOSE_PARTIAL"
  | "MOVE_SL_BE"
  | "CANCEL"
  /** Recognized so it can be reported as "info, no action" -- and so "TP1 hit" is never read as a new TP. */
  | "INFO";

export const KEYWORD_CATEGORIES: readonly KeywordCategory[] = [
  "BUY",
  "SELL",
  "PENDING",
  "SL",
  "TP",
  "ENTRY",
  "CLOSE",
  "CLOSE_PARTIAL",
  "MOVE_SL_BE",
  "CANCEL",
  "INFO",
];

export const DEFAULT_KEYWORDS: Readonly<Record<KeywordCategory, readonly string[]>> = {
  BUY: ["buy", "buy now", "long", "go long", "شراء", "شراء الآن", "اشتري", "اشتر", "شري", "باي", "لونج"],
  SELL: ["sell", "sell now", "short", "go short", "بيع", "بيع الآن", "بع", "بيعي", "سيل", "شورت"],
  PENDING: [
    "buy limit",
    "sell limit",
    "buy stop",
    "sell stop",
    "buylimit",
    "selllimit",
    "buystop",
    "sellstop",
    "limit order",
    "شراء معلق",
    "بيع معلق",
    "ليمت",
  ],
  SL: [
    "sl",
    "s/l",
    "s.l",
    "stop",
    "stop loss",
    "stoploss",
    "stop-loss",
    "ستوب",
    "الستوب",
    "ستوب لوز",
    "وقف",
    "الوقف",
    "وقف الخسارة",
    "وقف خسارة",
    "إيقاف الخسارة",
    "س ل",
  ],
  TP: [
    "tp",
    "tp1",
    "tp2",
    "tp3",
    "tp 1",
    "tp 2",
    "tp 3",
    "t/p",
    "take profit",
    "target",
    "target 1",
    "target 2",
    "target 3",
    "targets",
    "هدف",
    "الهدف",
    "الهدف الأول",
    "الهدف الثاني",
    "الهدف الثالث",
    "هدف أول",
    "هدف ثاني",
    "هدف ثالث",
    "أهداف",
    "الأهداف",
    "تي بي",
    "تيك بروفت",
    "جني الأرباح",
  ],
  // "من" ("from") is deliberately absent despite "بيع من 2350" being common:
  // it is one of the most frequent words in Arabic, and "أكثر من 50 نقطة"
  // would otherwise hand the engine an entry price of 50.
  ENTRY: [
    "entry",
    "enter",
    "entry price",
    "@",
    "at",
    "price",
    "zone",
    "دخول",
    "الدخول",
    "سعر",
    "السعر",
    "سعر الدخول",
    "منطقة",
    "منطقة دخول",
    "نقطة الدخول",
  ],
  CLOSE: [
    "close",
    "close now",
    "close all",
    "close it",
    "close trade",
    "close the trade",
    "close position",
    "close positions",
    "close everything",
    "exit",
    "exit now",
    "exit trade",
    "get out",
    "إغلاق",
    "اغلق",
    "أغلق",
    "اقفل",
    "إقفال",
    "سكر",
    "اخرج",
    "خروج",
    "إغلاق الصفقة",
    "إغلاق الآن",
    "أغلق الآن",
    "إغلاق الكل",
    "إغلاق جميع الصفقات",
    "اخرج الآن",
    "سكر الصفقة",
  ],
  // Bare "نص" (dialect "half") is deliberately absent: it also means "text",
  // and "نص ساعة" (half an hour) would halve an open trade.
  CLOSE_PARTIAL: [
    "close half",
    "close partial",
    "partial close",
    "partial",
    "secure half",
    "take half",
    "إغلاق نصف",
    "إغلاق النصف",
    "اغلاق جزئي",
    "جزئي",
    "نص العقد",
    "نص الصفقة",
    "اغلق النص",
    "اغلق نص",
  ],
  // Bare "be" is deliberately absent: "will be", "be careful" -- only the
  // unambiguous "sl to be"-style phrases are listed.
  MOVE_SL_BE: [
    "move sl to entry",
    "sl to entry",
    "sl to be",
    "sl be",
    "sl entry",
    "move to be",
    "move sl to be",
    "move stop to entry",
    "stop to entry",
    "breakeven",
    "break even",
    "break-even",
    "set be",
    "risk free",
    "riskfree",
    "الستوب على الدخول",
    "ستوب على الدخول",
    "الستوب دخول",
    "نقل الستوب للدخول",
    "نقل الستوب إلى الدخول",
    "وقف على الدخول",
    "تأمين",
    "تأمين الصفقة",
    "أمن الصفقة",
    "أمنوا الصفقة",
    "بدون مخاطرة",
    "ريسك فري",
  ],
  CANCEL: [
    "cancel",
    "cancelled",
    "canceled",
    "signal cancelled",
    "don't enter",
    "dont enter",
    "do not enter",
    "ignore",
    "إلغاء",
    "ألغي",
    "ملغي",
    "ملغية",
    "لا تدخل",
    "لا تدخلوا",
    "تجاهل",
  ],
  INFO: [
    "tp1 hit",
    "tp2 hit",
    "tp3 hit",
    "tp hit",
    "sl hit",
    "target hit",
    "target reached",
    "hit tp",
    "hit sl",
    "pips",
    "running",
    "in profit",
    "تم ضرب الهدف",
    "ضرب الهدف",
    "تحقق الهدف",
    "تم تحقيق الهدف",
    "ضرب الستوب",
    "ضرب وقف الخسارة",
    "نقطة",
    "نقاط",
    "بيبس",
    "بيب",
  ],
};

/**
 * Words for an instrument, keyed by canonical id (what utils/symbolMapper.ts
 * resolves onto the broker's own spelling). Any other instrument is still
 * recognized when written by name -- "EURJPY", "eur/jpy", "XAUUSD.m" -- via
 * normalizeSymbolId, so this table only needs the nicknames.
 */
export const DEFAULT_SYMBOL_KEYWORDS: Readonly<Record<string, readonly string[]>> = {
  XAUUSD: ["gold", "xau", "xauusd", "xau/usd", "xau usd", "goldspot", "ذهب", "الذهب", "دهب", "جولد", "غولد", "قولد"],
  XAGUSD: ["silver", "xag", "xagusd", "xag/usd", "فضة", "الفضة"],
  EURUSD: ["eurusd", "eur/usd", "euro", "fiber", "يورو", "اليورو", "يورو دولار"],
  GBPUSD: ["gbpusd", "gbp/usd", "cable", "pound", "باوند", "الباوند", "جنيه", "الجنيه", "كيبل"],
  USDJPY: ["usdjpy", "usd/jpy", "yen", "ين", "الين", "دولار ين"],
  BTCUSD: ["btc", "btcusd", "bitcoin", "بيتكوين", "البيتكوين", "بتكوين"],
  US30: ["us30", "dow", "dow jones", "داو", "داو جونز"],
  NAS100: ["nas100", "nasdaq", "us100", "ناسداك"],
};

/**
 * Bare words that are too common in ordinary chat to act on inside a long
 * message ("the price is close to TP", "ignore the noise"). They only count
 * when the whole message is short (SHORT_MESSAGE_MAX_TOKENS) -- or, for the
 * close words, when a percentage follows ("close 50%").
 */
export const SHORT_MESSAGE_ONLY_KEYWORDS: ReadonlySet<string> = new Set([
  "close",
  "exit",
  "partial",
  "ignore",
  "إغلاق",
  "اغلق",
  "أغلق",
  "اقفل",
  "سكر",
  "اخرج",
  "خروج",
  "جزئي",
  "تجاهل",
  "تأمين",
]);

/**
 * Direction words with a common non-trading meaning ("long day", "short
 * break", "باي" = "bye"). They open a signal only when the message also names
 * a symbol or carries a price -- a bare "باي باي" must never become a BUY on
 * the channel's default symbol.
 */
export const NEEDS_CONTEXT_KEYWORDS: ReadonlySet<string> = new Set([
  "long",
  "short",
  "باي",
  "سيل",
  "لونج",
  "شورت",
]);

/** A message with at most this many words counts as "short" for SHORT_MESSAGE_ONLY_KEYWORDS. */
export const SHORT_MESSAGE_MAX_TOKENS = 6;

/** Up to two words before a direction word that void it: "don't buy", "لا تبيع". */
export const NEGATION_WORDS: ReadonlySet<string> = new Set([
  "don't",
  "dont",
  "do",
  "not",
  "no",
  "never",
  "avoid",
  "لا",
  "ما",
  "مش",
  "بلاش",
  "ممنوع",
]);

/** Unit words right after a number that make it a distance in pips rather than a price. */
export const PIP_UNIT_WORDS: readonly string[] = ["pips", "pip", "points", "point", "نقطة", "نقاط", "بيبس", "بيب"];

/** The trader's own additions, layered on top of the defaults (never replacing them). */
export interface KeywordBookExtras {
  categories?: Partial<Record<KeywordCategory, readonly string[]>>;
  symbols?: Readonly<Record<string, readonly string[]>>;
}

const HARAKAT_AND_TATWEEL = /[ً-ٰٟـ]/g;
const EXTENDED_PICTOGRAPHIC = /[\p{Extended_Pictographic}️‍]/gu;
const DIRECTIONAL_MARKS = /[‎‏‪-‮⁦-⁩]/g;

/**
 * Brings a message (and every keyword) onto one spelling so matching is a
 * plain comparison:
 *   - lowercase; curly apostrophes -> "'"
 *   - Arabic harakat and tatweel removed; أ/إ/آ/ٱ -> ا; ة -> ه; ى -> ي
 *   - Arabic-Indic (٠-٩) and Persian (۰-۹) digits -> 0-9; "٫" -> "."; "٬" removed
 *   - "2,350" / "65,000" (1-3 digits, comma, exactly three digits) -> the
 *     thousands separator is removed. Any other comma stays a separator, so
 *     "tp 2340,2330" is still two targets.
 *   - emoji and bidi control marks -> space; runs of spaces collapsed, newlines kept
 */
export function normalizeSignalText(raw: string): string {
  let text = raw
    .toLowerCase()
    .replace(/[‘’ʼ]/g, "'")
    .replace(HARAKAT_AND_TATWEEL, "")
    .replace(/[أإآٱ]/g, "ا")
    .replace(/ة/g, "ه")
    .replace(/ى/g, "ي")
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/٫/g, ".")
    .replace(/٬/g, "")
    .replace(/،/g, ",")
    .replace(EXTENDED_PICTOGRAPHIC, " ")
    .replace(DIRECTIONAL_MARKS, " ");
  text = text.replace(/(?<![\d.])(\d{1,3}),(\d{3})(?!\d)/g, "$1$2");
  return text
    .replace(/[^\S\n]+/g, " ")
    .replace(/ *\n */g, "\n")
    .trim();
}
