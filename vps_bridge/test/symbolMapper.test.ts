import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import {
  normalizeSymbolId,
  SymbolCatalog,
  symbolCatalog,
  SYMBOL_BEARING_TYPES,
  withResolvedSymbol,
} from "../src/utils/symbolMapper";
import { typesWithTopLevelSymbol } from "../src/schemas/validator";

/**
 * Dynamic Symbol Synchronization (see src/utils/symbolMapper.ts). The rule
 * these tests exist to pin down is the conservative one: resolution may
 * translate a canonical id onto the broker's spelling, but it must never
 * rewrite a symbol the trader already addressed correctly, and it must
 * never invent a match it isn't sure about -- a wrong guess here means
 * trading the wrong instrument.
 */
describe("normalizeSymbolId", () => {
  it("leaves a plain FX pair alone", () => {
    expect(normalizeSymbolId("EURUSD")).toBe("EURUSD");
  });

  it("uppercases and trims", () => {
    expect(normalizeSymbolId("  eurusd  ")).toBe("EURUSD");
  });

  it("strips delimited broker suffixes", () => {
    expect(normalizeSymbolId("XAUUSD.m")).toBe("XAUUSD");
    expect(normalizeSymbolId("XAUUSD.a")).toBe("XAUUSD");
    expect(normalizeSymbolId("EURUSD_i")).toBe("EURUSD");
    expect(normalizeSymbolId("EURUSD-ECN")).toBe("EURUSD");
    expect(normalizeSymbolId("US30.cash")).toBe("US30");
  });

  it("strips a leading broker marker", () => {
    expect(normalizeSymbolId("#EURUSD")).toBe("EURUSD");
  });

  it("strips undelimited suffixes when the remainder is a recognizable pair", () => {
    expect(normalizeSymbolId("XAUUSDm")).toBe("XAUUSD");
    expect(normalizeSymbolId("EURUSDpro")).toBe("EURUSD");
    expect(normalizeSymbolId("GBPJPYmicro")).toBe("GBPJPY");
    expect(normalizeSymbolId("NAS100m")).toBe("NAS100");
  });

  it("maps broker names that share no root with their canonical id", () => {
    expect(normalizeSymbolId("GOLD")).toBe("XAUUSD");
    expect(normalizeSymbolId("GOLD.m")).toBe("XAUUSD");
    expect(normalizeSymbolId("SILVER")).toBe("XAGUSD");
    expect(normalizeSymbolId("DAX")).toBe("GER40");
    expect(normalizeSymbolId("USTEC")).toBe("NAS100");
  });

  it("does not amputate a name that merely ends in suffix-looking letters", () => {
    // The naive "strip trailing letters" rule would turn these into
    // PLAT/PALLAD/BRE -- the remainder has to be a recognized instrument.
    expect(normalizeSymbolId("PLATINUM")).toBe("XPTUSD");
    expect(normalizeSymbolId("PALLADIUM")).toBe("XPDUSD");
  });

  it("returns an unrecognized symbol unchanged rather than guessing", () => {
    expect(normalizeSymbolId("TSLA")).toBe("TSLA");
    expect(normalizeSymbolId("SOMETHINGODD")).toBe("SOMETHINGODD");
  });

  it("returns an empty string for blank input", () => {
    expect(normalizeSymbolId("   ")).toBe("");
  });
});

describe("SymbolCatalog.resolve", () => {
  const withCatalog = (symbols: string[]) => {
    const catalog = new SymbolCatalog();
    catalog.setSymbols("500123", symbols);
    return catalog;
  };

  it("returns the request untouched when the terminal has no catalog yet", () => {
    const catalog = new SymbolCatalog();
    expect(catalog.resolve("500123", "XAUUSD")).toBe("XAUUSD");
  });

  it("returns the request untouched when no accountId is known", () => {
    const catalog = withCatalog(["XAUUSDm"]);
    expect(catalog.resolve(undefined, "XAUUSD")).toBe("XAUUSD");
  });

  it("never rewrites a symbol the broker already has verbatim", () => {
    // "XAUUSD" exists here alongside "GOLD"; an exact hit must win outright
    // so a correctly-addressed order can't be talked onto another spelling.
    const catalog = withCatalog(["XAUUSD", "GOLD"]);
    expect(catalog.resolve("500123", "XAUUSD")).toBe("XAUUSD");
  });

  it("maps a canonical id onto the broker's suffixed spelling", () => {
    const catalog = withCatalog(["EURUSDm", "XAUUSDm", "GBPUSDm"]);
    expect(catalog.resolve("500123", "XAUUSD")).toBe("XAUUSDm");
  });

  it("maps a canonical id onto an aliased broker name", () => {
    const catalog = withCatalog(["EURUSD", "GOLD"]);
    expect(catalog.resolve("500123", "XAUUSD")).toBe("GOLD");
  });

  it("corrects casing against the broker's own spelling", () => {
    const catalog = withCatalog(["XAUUSDm"]);
    expect(catalog.resolve("500123", "xauusdm")).toBe("XAUUSDm");
  });

  it("picks the plainest spelling deterministically when several variants exist", () => {
    const catalog = withCatalog(["XAUUSD.raw", "XAUUSD.ecn"]);
    // Same length -- lexicographic tie-break keeps the choice stable across
    // restarts instead of depending on Market Watch ordering.
    expect(catalog.resolve("500123", "GOLD")).toBe("XAUUSD.ecn");
  });

  it("returns the request untouched when nothing in the catalog matches", () => {
    const catalog = withCatalog(["EURUSD", "GBPUSD"]);
    expect(catalog.resolve("500123", "XAUUSD")).toBe("XAUUSD");
  });

  it("replaces the cached list wholesale on re-export", () => {
    const catalog = withCatalog(["XAUUSDm"]);
    catalog.setSymbols("500123", ["EURUSD"]);
    expect(catalog.list("500123").map((e) => e.broker)).toEqual(["EURUSD"]);
    expect(catalog.resolve("500123", "XAUUSD")).toBe("XAUUSD");
  });

  it("drops blank and duplicate entries from an export", () => {
    const catalog = withCatalog(["EURUSD", "  ", "EURUSD", "GBPUSD"]);
    expect(catalog.list("500123").map((e) => e.broker)).toEqual(["EURUSD", "GBPUSD"]);
  });

  it("forgets a terminal's catalog on clear", () => {
    const catalog = withCatalog(["XAUUSDm"]);
    catalog.clear("500123");
    expect(catalog.hasCatalog("500123")).toBe(false);
    expect(catalog.resolve("500123", "XAUUSD")).toBe("XAUUSD");
  });
});

describe("SymbolCatalog.isAvailable", () => {
  const catalog = new SymbolCatalog();
  catalog.setSymbols("500123", ["EURUSDm", "XAUUSDm"]);

  it("recognizes both the broker spelling and the canonical id", () => {
    expect(catalog.isAvailable("500123", "XAUUSDm")).toBe(true);
    expect(catalog.isAvailable("500123", "XAUUSD")).toBe(true);
    expect(catalog.isAvailable("500123", "GOLD")).toBe(true);
  });

  it("reports a symbol the terminal doesn't carry", () => {
    expect(catalog.isAvailable("500123", "USDJPY")).toBe(false);
  });

  it("reports false for an unknown or unresolved account", () => {
    expect(catalog.isAvailable("999999", "EURUSD")).toBe(false);
    expect(catalog.isAvailable(undefined, "EURUSD")).toBe(false);
  });
});

describe("withResolvedSymbol", () => {
  it("leaves payloads for symbol-less command types alone", () => {
    const payload = { enabled: true };
    expect(withResolvedSymbol("CLOSE_ALL", payload, "500123")).toBe(payload);
  });

  it("leaves a payload without a string symbol alone", () => {
    const payload = { orderId: "abc" };
    expect(withResolvedSymbol("EXECUTE_ORDER", payload, "500123")).toBe(payload);
  });

  it("tolerates a non-object payload", () => {
    expect(withResolvedSymbol("EXECUTE_ORDER", null, "500123")).toBeNull();
  });

  it("returns the same object when nothing needed changing", () => {
    // The shared catalog has no entry for this account in this test file,
    // so resolution is a no-op -- and a no-op must not clone the payload.
    const payload = { symbol: "EURUSD", volume: 1 };
    expect(withResolvedSymbol("EXECUTE_ORDER", payload, "no-such-account")).toBe(payload);
  });

  it("resolves every type whose schema declares a top-level symbol", () => {
    // The failure this guards is silent and expensive: a symbol-bearing type
    // missing from SYMBOL_BEARING_TYPES still validates, still ACKs
    // `delivered: true`, and on a suffixed-symbol broker (Exness "XAUUSDm")
    // reaches the EA naming an instrument that does not exist there -- so a
    // breakeven rule arms on nothing, or an analysis request answers "no data
    // for XAUUSD yet" forever. tsc cannot see any of that.
    //
    // SUBSCRIBE_SYMBOLS is not a counterexample: its field is `symbols`, not
    // `symbol`, and its values are already broker-native (see
    // SubscribeSymbolsPayload's doc comment for why it stays unresolved).
    const declared = typesWithTopLevelSymbol();
    expect(declared.length).toBeGreaterThan(0);
    expect([...declared].sort()).toEqual([...SYMBOL_BEARING_TYPES].sort());
  });

  it("maps the canonical id onto the broker spelling for the types that used to be skipped", () => {
    // Regression for the types that were forwarded to the EA (or answered from
    // a symbol-keyed cache) while absent from SYMBOL_BEARING_TYPES. Uses the
    // process-wide catalog because that is the one withResolvedSymbol reads.
    symbolCatalog.setSymbols("suffixed-broker", ["XAUUSDm", "EURUSDm"]);
    try {
      for (const type of [
        "SET_SYMBOL_BREAKEVEN_CLOSE",
        "REQUEST_STRUCTURE_ANALYSIS",
        "START_PROFIT_CYCLE",
        "GET_REGIME_SNAPSHOT",
        "GET_STRUCTURE_SNAPSHOT",
      ]) {
        const resolved = withResolvedSymbol(type, { symbol: "XAUUSD" }, "suffixed-broker");
        expect(resolved, `${type} left its symbol unresolved`).toEqual({ symbol: "XAUUSDm" });
      }
    } finally {
      symbolCatalog.clear("suffixed-broker");
    }
  });
});

describe("normalizeSymbolId shared vectors (mirrored by the Flutter app)", () => {
  const vectors = JSON.parse(
    readFileSync(join(__dirname, "fixtures", "symbol_normalize_vectors.json"), "utf8"),
  ) as { input: string; canonical: string }[];
  it.each(vectors)("$input -> $canonical", ({ input, canonical }) => {
    expect(normalizeSymbolId(input)).toBe(canonical);
  });
});

describe("SymbolCatalog.diagnose", () => {
  it("maps a cent-suffixed source symbol onto a plain broker symbol", () => {
    const catalog = new SymbolCatalog();
    catalog.setSymbols("fx", ["EURUSD", "XAUUSD", "GBPUSD"]);
    expect(catalog.diagnose("fx", "XAUUSDc")).toMatchObject({ status: "ok", symbol: "XAUUSD" });
  });

  it("maps onto GOLD-style and dotted-suffix brokers", () => {
    const catalog = new SymbolCatalog();
    catalog.setSymbols("a", ["GOLD"]);
    catalog.setSymbols("b", ["XAUUSD.r"]);
    expect(catalog.diagnose("a", "XAUUSDc").symbol).toBe("GOLD");
    expect(catalog.diagnose("b", "XAUUSDc").symbol).toBe("XAUUSD.r");
  });

  it("reports no-match, with similar names, instead of passing the symbol through", () => {
    const catalog = new SymbolCatalog();
    catalog.setSymbols("fx", ["EURUSD", "XAGUSD"]);
    const result = catalog.diagnose("fx", "XAUUSDc");
    expect(result.status).toBe("no-match");
    expect(result.symbol).toBe("XAUUSDc");
  });

  it("reports no-catalog when nothing was exported", () => {
    expect(new SymbolCatalog().diagnose("fx", "XAUUSDc").status).toBe("no-catalog");
  });
});
