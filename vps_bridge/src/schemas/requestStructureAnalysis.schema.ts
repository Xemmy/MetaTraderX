import { STRUCTURE_PRESETS } from "./types";

/**
 * On-demand re-run of the Multi-Timeframe Structure & POI Engine against a
 * different timeframe preset -- "show me the same breakdown as if it were on
 * M1".
 *
 * This is the one analysis message that IS relayed to the EA (it appears in
 * relay.ts's forwardedToEa, unlike GET_REGIME_SNAPSHOT and
 * GET_STRUCTURE_SNAPSHOT). It has to be: the bridge caches exactly one
 * structural reading per account -- the EA's default preset -- and a re-run on
 * SCALP reads M15/M5/M1 bars that were never fetched, so no cache can answer
 * it.
 *
 * Still strictly read-only. It carries no order fields, the EA answers it with
 * a single MTF_STRUCTURE broadcast and nothing else, and no code path from it
 * reaches OrderSend. Because it does spend MT5 tick budget on demand, the EA
 * rate-limits consecutive runs (InpMtfMinManualIntervalSeconds).
 *
 * `preset` is a closed enum rather than three free-form timeframe fields, the
 * same way deployStrategyX.schema.ts constrains `overrideGuard`: the app can
 * request one of three vetted triplets and nothing else, so a malformed or
 * hostile client cannot drive the EA into copying an arbitrary amount of
 * history. mt5_ea/MtfStructureAnalyzer.mqh's MtfResolvePreset is the single
 * place the preset -> timeframe mapping lives.
 *
 * `symbol` uses the same 1-16 bound as every other symbol field and is NOT
 * case-normalized (broker suffixes are case-sensitive, e.g. Exness "XAUUSDm").
 * `requestId` is optional and opaque -- the EA echoes it on the resulting
 * MTF_STRUCTURE so the app can tell its own re-run's reply apart from the EA's
 * periodic broadcast.
 */
export const requestStructureAnalysisSchema = {
  $id: "REQUEST_STRUCTURE_ANALYSIS",
  type: "object",
  additionalProperties: false,
  required: ["symbol", "preset"],
  properties: {
    symbol: { type: "string", minLength: 1, maxLength: 16 },
    preset: { type: "string", enum: STRUCTURE_PRESETS },
    requestId: { type: "string", minLength: 1, maxLength: 32 },
  },
} as const;
