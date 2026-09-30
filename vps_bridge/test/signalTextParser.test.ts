import { describe, expect, it } from "vitest";
import { KeywordSignalParser, parseSignalText } from "../src/signals/signalTextParser";
import { DEFAULT_KEYWORDS, KEYWORD_CATEGORIES, normalizeSignalText } from "../src/signals/signalKeywords";

/**
 * Keyword parser for Telegram signals (docs/TELEGRAM_SIGNALS_PLAN.md). The
 * rules pinned here are the safety ones as much as the happy paths: a number
 * is only ever reported if it was in the message next to its word, and an
 * everyday word never becomes a trade by itself.
 */

describe("normalizeSignalText", () => {
  it("unifies Arabic spellings and removes harakat/tatweel", () => {
    expect(normalizeSignalText("إغلاق الصفقة")).toBe("اغلاق الصفقه");
    expect(normalizeSignalText("الآن")).toBe("الان");
    expect(normalizeSignalText("بَيْع")).toBe("بيع");
    expect(normalizeSignalText("ذهـــب")).toBe("ذهب");
    expect(normalizeSignalText("إلى")).toBe("الي");
  });

  it("converts Arabic-Indic and Persian digits and the Arabic decimal mark", () => {
    expect(normalizeSignalText("٢٣٥٠٫٥٠")).toBe("2350.50");
    expect(normalizeSignalText("۲۳۶۵")).toBe("2365");
  });

  it("drops thousands separators but keeps list commas", () => {
    expect(normalizeSignalText("2,350.50")).toBe("2350.50");
    expect(normalizeSignalText("65,000")).toBe("65000");
    expect(normalizeSignalText("tp 2340,2330")).toBe("tp 2340,2330");
    expect(normalizeSignalText("2350,500")).toBe("2350,500");
  });

  it("strips emoji and collapses spaces but keeps line breaks", () => {
    expect(normalizeSignalText("🔥 SELL   GOLD 🔥\n  TP 2340 ✅")).toBe("sell gold\ntp 2340");
  });
});

describe("every default keyword is recognized", () => {
  // A keyword that silently never matches (a regex escaping slip, a prefix
  // rule eating it) is the failure mode of a data-driven word list.
  const expectedByCategory: Record<string, string[]> = {
    BUY: ["NEW_SIGNAL"],
    SELL: ["NEW_SIGNAL"],
    PENDING: ["PENDING_UNSUPPORTED"],
    CLOSE: ["MANAGE"],
    CLOSE_PARTIAL: ["MANAGE"],
    MOVE_SL_BE: ["MANAGE"],
    CANCEL: ["CANCEL"],
    INFO: ["INFO"],
  };
  for (const category of KEYWORD_CATEGORIES) {
    for (const word of DEFAULT_KEYWORDS[category]) {
      it(`${category}: "${word}"`, () => {
        // Direction words that need context get a symbol; SL/TP/entry words get a number.
        const needsNumber = category === "SL" || category === "TP" || category === "ENTRY";
        const text = needsNumber ? `${word} 2350` : category === "BUY" || category === "SELL" ? `${word} gold` : word;
        const parsed = parseSignalText(text);
        expect(parsed.hits.some((h) => h.category === category && h.active)).toBe(true);
        const expected = expectedByCategory[category];
        if (expected) expect(expected).toContain(parsed.kind);
      });
    }
  }
});

describe("new signals", () => {
  it("reads a full one-line English signal", () => {
    const parsed = parseSignalText("SELL GOLD @ 2350-2355 SL 2365 TP 2340 TP 2330");
    expect(parsed.kind).toBe("NEW_SIGNAL");
    expect(parsed.side).toBe("SELL");
    expect(parsed.symbol).toBe("XAUUSD");
    expect(parsed.entry).toBe(2352.5);
    expect(parsed.sl).toEqual({ value: 2365, unit: "PRICE" });
    expect(parsed.tps).toEqual([
      { value: 2340, unit: "PRICE" },
      { value: 2330, unit: "PRICE" },
    ]);
  });

  it("reads a multi-line signal with numbered targets", () => {
    const parsed = parseSignalText("XAUUSD SELL NOW 2350\nTP1: 2340\nTP2: 2330\nTP3: 2320\nSL: 2365");
    expect(parsed.kind).toBe("NEW_SIGNAL");
    expect(parsed.entry).toBe(2350);
    expect(parsed.sl?.value).toBe(2365);
    expect(parsed.tps.map((t) => t.value)).toEqual([2340, 2330, 2320]);
  });

  it("reads a multi-line Arabic signal with Arabic digits", () => {
    const parsed = parseSignalText("الذهب بيع الآن ٢٣٥٠\nالهدف الأول ٢٣٤٠\nالهدف الثاني ٢٣٣٠\nوقف الخسارة ٢٣٦٥");
    expect(parsed.kind).toBe("NEW_SIGNAL");
    expect(parsed.side).toBe("SELL");
    expect(parsed.symbol).toBe("XAUUSD");
    expect(parsed.entry).toBe(2350);
    expect(parsed.sl?.value).toBe(2365);
    expect(parsed.tps.map((t) => t.value)).toEqual([2340, 2330]);
  });

  it("reads the bare direction the channel posts first, leaving symbol and SL to later messages", () => {
    const parsed = parseSignalText("SELL");
    expect(parsed.kind).toBe("NEW_SIGNAL");
    expect(parsed.side).toBe("SELL");
    expect(parsed.symbol).toBeUndefined();
    expect(parsed.sl).toBeUndefined();
  });

  it("accepts Arabic prefixes on words", () => {
    expect(parseSignalText("شراء بالذهب").symbol).toBe("XAUUSD");
    expect(parseSignalText("والذهب شراء").side).toBe("BUY");
    expect(parseSignalText("بيع للذهب").symbol).toBe("XAUUSD");
  });

  it("does not read 'بين' (between) as the yen", () => {
    const parsed = parseSignalText("بيع الذهب بين 2350 و 2355");
    expect(parsed.symbol).toBe("XAUUSD");
    expect(parsed.hits.some((h) => h.symbol === "USDJPY")).toBe(false);
  });

  it("recognizes a pair written by its own name", () => {
    const parsed = parseSignalText("EURJPY buy 162.50 sl 162.00 tp 163.20");
    expect(parsed.symbol).toBe("EURJPY");
    expect(parsed.entry).toBe(162.5);
    expect(parsed.sl?.value).toBe(162);
    expect(parsed.tps[0].value).toBe(163.2);
  });

  it("reads SL glued to its number and thousands separators", () => {
    const parsed = parseSignalText("gold sell 2,350.50 sl2365");
    expect(parsed.entry).toBe(2350.5);
    expect(parsed.sl?.value).toBe(2365);
  });

  it("reads an SL given in pips as a distance", () => {
    const parsed = parseSignalText("buy gold sl 30 pips");
    expect(parsed.sl).toEqual({ value: 30, unit: "PIPS" });
    expect(parseSignalText("شراء ذهب ستوب 30 نقطة").sl).toEqual({ value: 30, unit: "PIPS" });
  });

  it("keeps at most three targets", () => {
    const parsed = parseSignalText("sell gold tp 2340 2330 2320 2310");
    expect(parsed.tps.map((t) => t.value)).toEqual([2340, 2330, 2320]);
    expect(parsed.notes.join()).toContain("only the first 3");
  });

  it("drops an SL and targets on the wrong side of entry", () => {
    const parsed = parseSignalText("buy gold 2350 sl 2360 tp 2340 tp 2370");
    expect(parsed.sl).toBeUndefined();
    expect(parsed.tps.map((t) => t.value)).toEqual([2370]);
    expect(parsed.notes.length).toBeGreaterThan(0);
  });

  it("does not take a ratio or a time for an entry", () => {
    const parsed = parseSignalText("sell gold RR 1:2 at 10:30");
    expect(parsed.entry).toBeUndefined();
  });

  it("does not take numbers on other lines for an entry", () => {
    const parsed = parseSignalText("sell gold\nsignal 30/09");
    expect(parsed.entry).toBeUndefined();
  });

  it("ignores a timeframe glued to a letter", () => {
    const parsed = parseSignalText("sell gold m5");
    expect(parsed.entry).toBeUndefined();
  });
});

describe("safety rules", () => {
  it("both directions in one message is ambiguous", () => {
    expect(parseSignalText("sell gold, if it breaks 2380 buy").kind).toBe("AMBIGUOUS");
  });

  it("two symbols in one new signal is ambiguous", () => {
    expect(parseSignalText("buy gold and silver").kind).toBe("AMBIGUOUS");
  });

  it("a negated direction is not a signal", () => {
    const parsed = parseSignalText("don't buy gold yet");
    expect(parsed.kind).not.toBe("NEW_SIGNAL");
    expect(parsed.notes.join()).toContain("negated");
    expect(parseSignalText("لا بيع الان").kind).not.toBe("NEW_SIGNAL");
  });

  it("'باي باي' (bye bye) is not a BUY", () => {
    expect(parseSignalText("باي باي").kind).toBe("NOISE");
  });

  it("'long'/'short' need a symbol or price", () => {
    expect(parseSignalText("long day today").kind).toBe("NOISE");
    expect(parseSignalText("gold short").side).toBe("SELL");
  });

  it("pending orders are recognized and not read as market orders", () => {
    const parsed = parseSignalText("buy limit gold 2340 sl 2330");
    expect(parsed.kind).toBe("PENDING_UNSUPPORTED");
    expect(parsed.side).toBe("BUY");
    expect(parseSignalText("بيع معلق ذهب 2360").side).toBe("SELL");
  });

  it("'close' inside ordinary chat does nothing", () => {
    expect(parseSignalText("the price is close to our target guys be patient").kind).toBe("NOISE");
  });

  it("'نص ساعة' (half an hour) is not close half", () => {
    expect(parseSignalText("نص ساعة وندخل").kind).toBe("NOISE");
  });

  it("'will be' is not move-to-breakeven", () => {
    expect(parseSignalText("it will be a good week").kind).toBe("NOISE");
  });

  it("'TP1 hit' reports info, not a new target", () => {
    const parsed = parseSignalText("TP1 hit ✅ +50 pips");
    expect(parsed.kind).toBe("INFO");
    expect(parsed.tps).toEqual([]);
  });
});

describe("updates and follow-ups", () => {
  it("an SL on its own is an update", () => {
    const parsed = parseSignalText("SL 2365");
    expect(parsed.kind).toBe("UPDATE");
    expect(parsed.sl?.value).toBe(2365);
  });

  it("Arabic targets on their own are an update", () => {
    const parsed = parseSignalText("الأهداف ٢٣٤٠ / ٢٣٣٠");
    expect(parsed.kind).toBe("UPDATE");
    expect(parsed.tps.map((t) => t.value)).toEqual([2340, 2330]);
  });

  it("close now", () => {
    expect(parseSignalText("CLOSE NOW").actions).toEqual([{ type: "CLOSE" }]);
    expect(parseSignalText("اغلاق الصفقة الان").actions).toEqual([{ type: "CLOSE" }]);
  });

  it("close half, and close with a percentage", () => {
    expect(parseSignalText("close half").actions).toEqual([{ type: "CLOSE_PARTIAL", percent: 50 }]);
    expect(parseSignalText("close 30%").actions).toEqual([{ type: "CLOSE_PARTIAL", percent: 30 }]);
    expect(parseSignalText("اغلاق جزئي").actions).toEqual([{ type: "CLOSE_PARTIAL", percent: 50 }]);
  });

  it("close part and move SL to entry in one long message", () => {
    const parsed = parseSignalText("Close 50% now and move sl to entry please guys");
    expect(parsed.kind).toBe("MANAGE");
    expect(parsed.actions).toEqual([{ type: "CLOSE_PARTIAL", percent: 50 }, { type: "MOVE_SL_BE" }]);
  });

  it("'TP1 hit, move SL to entry' is a move to breakeven", () => {
    expect(parseSignalText("TP1 hit ✅ move SL to entry").actions).toEqual([{ type: "MOVE_SL_BE" }]);
    expect(parseSignalText("تم ضرب الهدف الأول ✅ نقل الستوب للدخول").actions).toEqual([{ type: "MOVE_SL_BE" }]);
  });

  it("a full close overrides partial/breakeven in the same message", () => {
    expect(parseSignalText("close all, forget breakeven").actions).toEqual([{ type: "CLOSE" }]);
  });

  it("cancel wins over everything", () => {
    expect(parseSignalText("sell gold cancelled").kind).toBe("CANCEL");
    expect(parseSignalText("لا تدخل").kind).toBe("CANCEL");
  });
});

describe("trader's extra words", () => {
  it("adds words per category and symbol without changing the defaults", () => {
    const parser = new KeywordSignalParser({
      categories: { SELL: ["دخول بيع"] },
      symbols: { XAUUSD: ["الاصفر"] },
    });
    const parsed = parser.parse("دخول بيع الاصفر");
    expect(parsed.kind).toBe("NEW_SIGNAL");
    expect(parsed.side).toBe("SELL");
    expect(parsed.symbol).toBe("XAUUSD");
    expect(parser.parse("sell gold").side).toBe("SELL");
  });

  it("cannot move a built-in word to another category", () => {
    const parser = new KeywordSignalParser({ categories: { BUY: ["sell"] } });
    expect(parser.parse("sell gold").side).toBe("SELL");
  });
});
