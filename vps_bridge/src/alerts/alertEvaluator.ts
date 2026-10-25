/**
 * Pure evaluation for price/trend/P&L alert rules -- a port of
 * android_app/lib/core/utils/alert_evaluator.dart, which this replaces as
 * the one place rules are evaluated (the bridge sees every frame around the
 * clock; the app only while it's open). No I/O, tested in
 * test/alertEvaluator.test.ts.
 *
 * EDGE-TRIGGERED, NOT LEVEL-TRIGGERED. Each evaluation computes whether the
 * rule's condition is true *right now* and compares that against the
 * `conditionMet` persisted from the previous evaluation. A rule only fires
 * on the false-to-true transition, so a price resting on a level fires
 * once, not on every tick. Re-arming needs the condition to go false again,
 * plus `cooldownSeconds` as a backstop against a price oscillating right at
 * the threshold.
 */
import type { AlertRuleDefinition } from "../schemas/types";

export interface AlertRuleState {
  conditionMet: boolean;
  /** Epoch ms. */
  lastFiredAt?: number;
}

export interface AlertEvaluationOutcome {
  conditionMet: boolean;
  fired: boolean;
}

/** The readings a rule may need; whichever the current frame carries. */
export interface AlertReadings {
  price?: number;
  regimeDirection?: "UP" | "DOWN" | "FLAT";
  netPnl?: number;
}

function cooldownElapsed(rule: AlertRuleDefinition, state: AlertRuleState, nowMs: number): boolean {
  if (state.lastFiredAt === undefined) return true;
  return nowMs - state.lastFiredAt >= rule.cooldownSeconds * 1000;
}

export function conditionMet(rule: AlertRuleDefinition, readings: AlertReadings): boolean | undefined {
  const up = rule.direction === "up";
  switch (rule.kind) {
    case "priceCross":
      if (readings.price === undefined) return undefined;
      return up ? readings.price >= rule.threshold : readings.price <= rule.threshold;
    case "percentMove": {
      if (readings.price === undefined) return undefined;
      // A rule with no anchor can't define a move -- "false", never a crash.
      const anchor = rule.anchorPrice;
      if (anchor === undefined || anchor === 0) return false;
      const percentMove = ((readings.price - anchor) / anchor) * 100;
      return up ? percentMove >= rule.threshold : percentMove <= -rule.threshold;
    }
    case "trendFlip":
      // A missing direction (no reading yet, or an EA build that predates
      // the field) never satisfies the condition.
      if (readings.regimeDirection === undefined) return false;
      return readings.regimeDirection === (up ? "UP" : "DOWN");
    case "pnlThreshold":
      if (readings.netPnl === undefined) return undefined;
      return up ? readings.netPnl >= rule.threshold : readings.netPnl <= rule.threshold;
  }
}

/**
 * Returns undefined when the frame doesn't carry the reading this rule
 * needs (e.g. a priceCross rule on a MARKET_REGIME frame) -- the caller
 * must leave the rule's state untouched then, not treat a missing reading
 * as "condition false".
 */
export function evaluateAlertRule(
  rule: AlertRuleDefinition,
  state: AlertRuleState,
  readings: AlertReadings,
  nowMs: number
): AlertEvaluationOutcome | undefined {
  const next = conditionMet(rule, readings);
  if (next === undefined) return undefined;
  const fired = rule.enabled && !state.conditionMet && next && cooldownElapsed(rule, state, nowMs);
  return { conditionMet: next, fired };
}

/** Same wording the app's local notifications used. */
export function buildAlertMessage(rule: AlertRuleDefinition, readings: AlertReadings): string {
  switch (rule.kind) {
    case "priceCross":
      return `${rule.symbol} crossed ${rule.direction === "up" ? "above" : "below"} ${rule.threshold}.`;
    case "percentMove":
      return `${rule.symbol} moved ${rule.threshold}% ${rule.direction} from where the rule was set.`;
    case "trendFlip":
      return `${rule.symbol} flipped ${rule.direction}.`;
    case "pnlThreshold":
      return `${rule.symbol} net P&L reached ${(readings.netPnl ?? 0).toFixed(2)}.`;
  }
}
