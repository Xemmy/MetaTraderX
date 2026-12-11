import { asRecord } from "../utils/asRecord";
import {
  STRUCTURE_FVG_TIMEFRAMES,
  type MtfFvg,
  type MtfStructurePayload,
  type StructureFvgTimeframe,
} from "../schemas/types";

const FVG_TIMEFRAMES = new Set<string>(STRUCTURE_FVG_TIMEFRAMES);

/**
 * The EA emits at most 18 (MTF_FVG_MAX: three per timeframe, at most six
 * timeframes). The headroom absorbs a later EA build reporting a little more
 * without a bridge change, while still bounding what a malformed or runaway
 * build can push into the connect-time replay burst -- same reasoning as
 * wsServer.ts's MAX_RELAYED_POIS.
 */
export const MAX_RELAYED_FVGS = 24;

/** The fair value gap fields of an MTF_STRUCTURE, after narrowing. */
export type StructureFvgFields = Pick<MtfStructurePayload, "fvgLookbackBars" | "fvgTimeframes" | "fvgs">;

/**
 * Defensively narrows the fair value gap fields of an EA-originated
 * MTF_STRUCTURE before wsServer.ts caches it for replay (see MtfFvg in
 * schemas/types.ts for what each field means).
 *
 * `fvgTimeframes` is the anchor. Without a usable array the EA either
 * predates gaps or has them switched off, and ALL three fields are dropped:
 * the app reads an absent list as "this EA does not report gaps" and an
 * empty one as "scanned, nothing open", so a stray `fvgs` without its list
 * of scanned timeframes must not turn the first into the second.
 *
 * Gaps are filtered one by one rather than rejected wholesale, like the POI
 * list: one unusable entry should not discard the rest. A gap on a timeframe
 * the same frame says it did not scan contradicts itself and is dropped.
 * Never consulted by a guard -- advisory, like the rest of the payload.
 */
export function narrowFvgFields(payload: Record<string, unknown>): StructureFvgFields {
  if (!Array.isArray(payload.fvgTimeframes)) return {};

  const fvgTimeframes: StructureFvgTimeframe[] = [];
  for (const raw of payload.fvgTimeframes as unknown[]) {
    if (typeof raw !== "string" || !FVG_TIMEFRAMES.has(raw)) continue;
    if (fvgTimeframes.includes(raw as StructureFvgTimeframe)) continue;
    fvgTimeframes.push(raw as StructureFvgTimeframe);
  }
  const scanned = new Set<string>(fvgTimeframes);

  const rawFvgs: unknown[] = Array.isArray(payload.fvgs) ? payload.fvgs : [];
  const fvgs: MtfFvg[] = [];
  for (const raw of rawFvgs) {
    const fvg = narrowFvg(raw, scanned);
    if (!fvg) continue;
    fvgs.push(fvg);
    if (fvgs.length >= MAX_RELAYED_FVGS) break;
  }

  const fields: StructureFvgFields = { fvgTimeframes, fvgs };
  const lookback = payload.fvgLookbackBars;
  if (typeof lookback === "number" && Number.isInteger(lookback) && lookback > 0) {
    fields.fvgLookbackBars = lookback;
  }
  return fields;
}

function narrowFvg(raw: unknown, scanned: ReadonlySet<string>): MtfFvg | undefined {
  const fvg = asRecord(raw);
  if (!fvg) return undefined;
  if (typeof fvg.timeframe !== "string" || !scanned.has(fvg.timeframe)) return undefined;
  if (fvg.direction !== "BULLISH" && fvg.direction !== "BEARISH") return undefined;
  if (fvg.side !== "ABOVE" && fvg.side !== "BELOW" && fvg.side !== "AT") return undefined;

  const { top, bottom, distancePips, sizePips, filledPercent, ageBars } = fvg;
  if (!isFiniteNumber(top) || !isFiniteNumber(bottom) || top <= 0 || bottom <= 0 || top < bottom) return undefined;
  if (!isFiniteNumber(distancePips) || distancePips < 0) return undefined;
  if (!isFiniteNumber(sizePips) || sizePips < 0) return undefined;
  if (!isFiniteNumber(filledPercent) || filledPercent < 0 || filledPercent > 100) return undefined;
  if (!isFiniteNumber(ageBars) || ageBars < 0) return undefined;

  return {
    timeframe: fvg.timeframe as StructureFvgTimeframe,
    direction: fvg.direction,
    top,
    bottom,
    side: fvg.side,
    distancePips,
    sizePips,
    filledPercent,
    ageBars,
    near: fvg.near === true,
  };
}

function isFiniteNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}
