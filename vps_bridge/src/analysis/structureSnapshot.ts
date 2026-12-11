import { config } from "../config";
import type { MtfStructurePayload, StructureSnapshotPayload } from "../schemas/types";

export interface StructureSnapshotInput {
  /** Symbol the app asked about, echoed back on the reply unchanged. */
  requestedSymbol: string;
  /** Latest cached MTF_STRUCTURE for the requesting account, if the EA has broadcast one yet (wsServer.ts's lastMtfStructureByAccount). */
  structure?: MtfStructurePayload;
  /** Injectable clock, for deterministic staleness assertions in tests. */
  nowMs?: number;
}

/**
 * Multi-Timeframe Structure & POI Engine: turns the EA's most recent
 * structural reading into the answer for the app's GET_STRUCTURE_SNAPSHOT.
 *
 * Unlike analysis/strategyRecommender.ts, this derives no verdict and makes
 * no recommendation -- the EA has already classified each timeframe and
 * located the points of interest, and inventing a second opinion on top would
 * just be a place for the two to disagree. This function's whole job is
 * availability, freshness, and a human-readable summary.
 *
 * Three things it deliberately does NOT do:
 *
 *   1. It never answers with another symbol's levels. This cache only ever
 *      holds the EA's *periodic* reading of its own attached chart symbol
 *      (see wsServer.ts's lastMtfStructureByAccount) -- an on-demand
 *      REQUEST_STRUCTURE_ANALYSIS reading for a different pair, which the app
 *      can request via the Structure Map screen's symbol picker, is relayed
 *      live and never lands here. So a GET_STRUCTURE_SNAPSHOT for anything
 *      but the chart symbol legitimately has no cached data -- exactly the
 *      stance recommendStrategy takes, and for the same reason: a structural
 *      map is only meaningful for the instrument it was measured on. The app
 *      still gets a live one, just via the on-demand channel instead of this
 *      cache.
 *   2. It never fabricates a level. When a reading is missing, or the Asian
 *      window was too thin to trust (`asianValid: false`), the corresponding
 *      fields come back null and `pois` comes back empty, so the app renders
 *      the absence rather than a price of 0.
 *   3. It never gates a trade. Nothing on the bridge reads this payload for
 *      any guard decision, and no risk module imports this file.
 */
export function buildStructureSnapshot({
  requestedSymbol,
  structure,
  nowMs = Date.now(),
}: StructureSnapshotInput): StructureSnapshotPayload {
  if (!structure || !symbolsMatch(structure.symbol, requestedSymbol)) {
    return unavailable(requestedSymbol, structure);
  }

  const ageMs = Math.max(0, nowMs - structure.timestamp);
  const stale = ageMs > config.analysis.structureStaleAfterMs;

  return {
    symbol: requestedSymbol,
    available: true,
    preset: structure.preset,
    macroTf: structure.macroTf,
    swingTf: structure.swingTf,
    entryTf: structure.entryTf,
    macroBias: structure.macroBias,
    swingBias: structure.swingBias,
    entryBias: structure.entryBias,
    macroHigh: structure.macroHigh,
    macroLow: structure.macroLow,
    macroRangePips: structure.macroRangePips,
    macroAtr: structure.macroAtr,
    swingHigh: structure.swingHigh,
    swingLow: structure.swingLow,
    swingRangePips: structure.swingRangePips,
    swingAtr: structure.swingAtr,
    asianValid: structure.asianValid,
    asianComplete: structure.asianComplete,
    // Gated on asianValid rather than passed through blindly: when the window
    // was too thin the EA's own high/low are meaningless, and a null is the
    // only honest way to say so.
    asianHigh: structure.asianValid ? structure.asianHigh : null,
    asianLow: structure.asianValid ? structure.asianLow : null,
    asianRangePips: structure.asianValid ? structure.asianRangePips : null,
    asianBars: structure.asianBars,
    asianStartHourGmt: structure.asianStartHourGmt,
    asianEndHourGmt: structure.asianEndHourGmt,
    serverGmtOffsetMinutes: structure.serverGmtOffsetMinutes,
    midPrice: structure.midPrice,
    pois: Array.isArray(structure.pois) ? structure.pois : [],
    // Passed through as-is, undefined -> null: a cached reading from an EA
    // build that predates this layer simply has none of these, same
    // "older build predates it" stance every optional field on
    // MtfStructurePayload already takes.
    vwap: structure.vwap ?? null,
    vwapUpperBand1: structure.vwapUpperBand1 ?? null,
    vwapLowerBand1: structure.vwapLowerBand1 ?? null,
    vwapUpperBand2: structure.vwapUpperBand2 ?? null,
    vwapLowerBand2: structure.vwapLowerBand2 ?? null,
    ema9: structure.ema9 ?? null,
    ema21: structure.ema21 ?? null,
    trendStatus: structure.trendStatus ?? "UNKNOWN",
    entryAtr: structure.entryAtr ?? null,
    stochK: structure.stochK ?? null,
    stochD: structure.stochD ?? null,
    stochZone: structure.stochZone ?? "UNKNOWN",
    directionalBias: structure.directionalBias ?? "UNKNOWN",
    confidence: structure.confidence ?? null,
    entryZoneLow: structure.entryZoneLow ?? null,
    entryZoneHigh: structure.entryZoneHigh ?? null,
    stopLoss: structure.stopLoss ?? null,
    takeProfit1: structure.takeProfit1 ?? null,
    takeProfit2: structure.takeProfit2 ?? null,
    invalidationNote: structure.invalidationNote ?? null,
    // Same pass-through stance. fvgTimeframes is what tells the app the EA
    // reports gaps at all, so without it the list is forced empty rather
    // than shown against an unknown set of scanned timeframes.
    fvgLookbackBars: structure.fvgLookbackBars ?? null,
    fvgTimeframes: Array.isArray(structure.fvgTimeframes) ? structure.fvgTimeframes : null,
    fvgs: Array.isArray(structure.fvgTimeframes) && Array.isArray(structure.fvgs) ? structure.fvgs : [],
    message: buildMessage({ structure, stale, ageMs }),
    asOfMs: structure.timestamp,
    ageMs,
    stale,
  };
}

/**
 * The "no usable reading" reply. Every numeric field is null and every bias
 * is UNKNOWN -- there is no partial-credit state here, because a structural
 * map with half its levels missing is more misleading than none at all.
 */
function unavailable(requestedSymbol: string, structure?: MtfStructurePayload): StructureSnapshotPayload {
  return {
    symbol: requestedSymbol,
    available: false,
    preset: null,
    macroTf: null,
    swingTf: null,
    entryTf: null,
    macroBias: "UNKNOWN",
    swingBias: "UNKNOWN",
    entryBias: "UNKNOWN",
    macroHigh: null,
    macroLow: null,
    macroRangePips: null,
    macroAtr: null,
    swingHigh: null,
    swingLow: null,
    swingRangePips: null,
    swingAtr: null,
    asianValid: false,
    asianComplete: false,
    asianHigh: null,
    asianLow: null,
    asianRangePips: null,
    asianBars: null,
    asianStartHourGmt: null,
    asianEndHourGmt: null,
    serverGmtOffsetMinutes: null,
    midPrice: null,
    pois: [],
    vwap: null,
    vwapUpperBand1: null,
    vwapLowerBand1: null,
    vwapUpperBand2: null,
    vwapLowerBand2: null,
    ema9: null,
    ema21: null,
    trendStatus: "UNKNOWN",
    entryAtr: null,
    stochK: null,
    stochD: null,
    stochZone: "UNKNOWN",
    directionalBias: "UNKNOWN",
    confidence: null,
    entryZoneLow: null,
    entryZoneHigh: null,
    stopLoss: null,
    takeProfit1: null,
    takeProfit2: null,
    invalidationNote: null,
    fvgLookbackBars: null,
    fvgTimeframes: null,
    fvgs: [],
    message: structure
      ? `No cached structural map for ${requestedSymbol} yet -- the EA's periodic reading is for ${structure.symbol}. ` +
        "Re-run the analysis for this symbol from the Structure Map screen to request a live one."
      : "Waiting for the first structural reading from MT5 -- no map yet.",
    asOfMs: null,
    ageMs: null,
    stale: false,
  };
}

/**
 * A plain-language summary of the three timeframes, rendered verbatim by the
 * app above the detailed sections.
 *
 * Every clause is built from a value that is actually present: the session
 * sentence is skipped entirely when the Asian window didn't qualify, rather
 * than being emitted with a placeholder. A sentence that says nothing
 * concrete is worse than one less sentence.
 */
function buildMessage({
  structure,
  stale,
  ageMs,
}: {
  structure: MtfStructurePayload;
  stale: boolean;
  ageMs: number;
}): string {
  const parts: string[] = [
    `${structure.macroTf} ${describeMacro(structure.macroBias)}, ` +
      `${structure.swingTf} ${describeSwing(structure.swingBias)}, ` +
      `${structure.entryTf} ${describeEntry(structure.entryBias)}.`,
  ];

  if (structure.asianValid) {
    parts.push(
      `Asian range ${structure.asianRangePips.toFixed(1)} pips ` +
        `(${structure.asianBars} ${structure.entryTf} bars, ` +
        `${structure.asianStartHourGmt}:00-${structure.asianEndHourGmt}:00 GMT).`
    );
  } else {
    parts.push("No usable Asian session for this symbol, so the session sweep levels are omitted.");
  }

  const near = (structure.pois ?? []).filter((poi) => poi.near);
  if (near.length > 0) {
    parts.push(`${near.length} point${near.length === 1 ? "" : "s"} of interest within the watch band.`);
  }

  // Only when the EA says which timeframes it scanned -- see the fvgs
  // pass-through above.
  const nearGaps = Array.isArray(structure.fvgTimeframes) ? (structure.fvgs ?? []).filter((fvg) => fvg.near) : [];
  if (nearGaps.length > 0) {
    parts.push(`${nearGaps.length} unfilled fair value gap${nearGaps.length === 1 ? "" : "s"} within the watch band.`);
  }

  // "UNKNOWN" means an EA build that predates the Indicator Confluence
  // Layer -- omitted entirely rather than narrated, same as every other
  // absent-reading case in this function.
  if (structure.directionalBias && structure.directionalBias !== "UNKNOWN") {
    parts.push(describeDirectional(structure.directionalBias, structure.confidence));
  }

  if (stale) {
    parts.push(`Reading is ${formatAge(ageMs)} old -- check that MT5 is still connected before acting on it.`);
  }

  return parts.join(" ");
}

function describeDirectional(
  bias: MtfStructurePayload["directionalBias"],
  confidence?: MtfStructurePayload["confidence"]
): string {
  if (bias === "NEUTRAL") return "No confluence setup right now -- VWAP, EMA trend and StochRSI don't agree.";
  const label = bias === "BULLISH" ? "Bullish" : "Bearish";
  const conf = confidence ? ` (${confidence.toLowerCase()} confidence)` : "";
  return `${label} confluence${conf} on the entry TF.`;
}

function describeMacro(bias: MtfStructurePayload["macroBias"]): string {
  if (bias === "RANGE_COMPRESSION") return "is compressing inside its corridor";
  if (bias === "EXPANSION") return "is expanding out of its corridor";
  return "has no reading";
}

function describeSwing(bias: MtfStructurePayload["swingBias"]): string {
  if (bias === "CONSOLIDATION") return "is consolidating";
  if (bias === "NEUTRAL") return "is neutral";
  return "has no reading";
}

function describeEntry(bias: MtfStructurePayload["entryBias"]): string {
  if (bias === "SWEEP_REVERT") return "swept a session extreme and reverted";
  if (bias === "NEUTRAL") return "is inside the session range";
  return "has no reading";
}

/**
 * Case-insensitive on purpose, matching strategyRecommender.ts's helper of
 * the same name: this only decides whether a cached reading describes the
 * symbol being asked about, and never reaches SymbolSelect, so matching
 * "xauusd" to the EA's "XAUUSD" is safe here even though normalizing case on
 * an outbound order would not be. Duplicated rather than shared so the two
 * analysis modules stay independent, the same way symbolExposure.ts is
 * written.
 */
function symbolsMatch(a: string, b: string): boolean {
  return a.trim().toUpperCase() === b.trim().toUpperCase();
}

function formatAge(ageMs: number): string {
  const minutes = Math.floor(ageMs / 60_000);
  if (minutes < 1) return `${Math.floor(ageMs / 1000)}s`;
  if (minutes < 60) return `${minutes}m`;
  return `${Math.floor(minutes / 60)}h${minutes % 60}m`;
}
