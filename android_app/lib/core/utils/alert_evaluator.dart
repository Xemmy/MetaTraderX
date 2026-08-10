/// Pure evaluation for price/trend alert rules (Phase 4 Price and Trend
/// Alerts). No widgets, no I/O -- same arrangement as
/// position_average_calculator.dart/rescue_calculator.dart, and tested the
/// same way.
///
/// EDGE-TRIGGERED, NOT LEVEL-TRIGGERED. Each evaluate* function computes
/// whether the rule's condition is true *right now* and compares that
/// against [AlertRule.conditionMet], which the caller persisted from the
/// previous evaluation. A rule only fires on the false-to-true transition,
/// so a price resting exactly on a level fires once, not on every tick that
/// happens to read it. Re-arming requires the condition to go back to false
/// (conditionMet flips back to false, then true again) -- plus
/// [AlertRule.cooldown] as a backstop against a price oscillating right at
/// the threshold from firing a storm even across a genuine re-arm.
///
/// This module never mutates an [AlertRule] -- callers (the notifier that
/// wires this into DashboardNotifier's TICK/MARKET_REGIME handling) apply
/// [AlertEvaluationOutcome] back via AlertRulesNotifier.applyEvaluation, and
/// decide there whether a fired one-shot rule disarms itself.
library;

import '../models/alert_rule.dart';
import '../models/market_regime.dart';

class AlertEvaluationOutcome {
  const AlertEvaluationOutcome({required this.conditionMet, required this.fired});

  /// Whether the rule's condition reads true on this evaluation. Callers
  /// persist this back onto the rule via
  /// `AlertRulesNotifier.applyEvaluation`'s `conditionMet` argument so the
  /// next tick's edge-trigger check has something to compare against.
  final bool conditionMet;

  /// True only on the tick the condition transitioned false -> true, the
  /// rule was enabled, and [AlertRule.cooldown] had elapsed since
  /// [AlertRule.lastFiredAt].
  final bool fired;
}

bool _cooldownElapsed(AlertRule rule, DateTime now) {
  final lastFired = rule.lastFiredAt;
  if (lastFired == null) return true;
  return now.difference(lastFired) >= rule.cooldown;
}

AlertEvaluationOutcome _edgeTrigger({
  required AlertRule rule,
  required bool nextConditionMet,
  required DateTime now,
}) {
  final fired = rule.enabled && !rule.conditionMet && nextConditionMet && _cooldownElapsed(rule, now);
  return AlertEvaluationOutcome(conditionMet: nextConditionMet, fired: fired);
}

/// [AlertRuleKind.priceCross]: [currentPrice] at or beyond [AlertRule.threshold]
/// in [AlertRule.direction].
bool priceCrossConditionMet(AlertRule rule, double currentPrice) {
  return rule.direction == AlertDirection.up ? currentPrice >= rule.threshold : currentPrice <= rule.threshold;
}

AlertEvaluationOutcome evaluatePriceCross({
  required AlertRule rule,
  required double currentPrice,
  required DateTime now,
}) {
  return _edgeTrigger(rule: rule, nextConditionMet: priceCrossConditionMet(rule, currentPrice), now: now);
}

/// [AlertRuleKind.percentMove]: [currentPrice] has moved [AlertRule.threshold]
/// percent from [AlertRule.anchorPrice] -- the price snapshotted the moment
/// the rule was created, never re-anchored while the rule is armed. Returns
/// false (never "no reading") when the rule carries no anchor, which should
/// not happen for a well-formed percentMove rule but must not crash the
/// evaluation pass for one that somehow does.
bool percentMoveConditionMet(AlertRule rule, double currentPrice) {
  final anchor = rule.anchorPrice;
  if (anchor == null || anchor == 0) return false;
  final percentMove = (currentPrice - anchor) / anchor * 100;
  return rule.direction == AlertDirection.up ? percentMove >= rule.threshold : percentMove <= -rule.threshold;
}

AlertEvaluationOutcome evaluatePercentMove({
  required AlertRule rule,
  required double currentPrice,
  required DateTime now,
}) {
  return _edgeTrigger(rule: rule, nextConditionMet: percentMoveConditionMet(rule, currentPrice), now: now);
}

/// [AlertRuleKind.trendFlip]: the symbol's MARKET_REGIME direction currently
/// reads as [AlertRule.direction]'s target (UP or DOWN). Null
/// [currentDirection] -- no reading yet, or an EA build that predates the
/// field -- never satisfies the condition.
bool trendFlipConditionMet(AlertRule rule, RegimeDirection? currentDirection) {
  if (currentDirection == null) return false;
  final target = rule.direction == AlertDirection.up ? RegimeDirection.up : RegimeDirection.down;
  return currentDirection == target;
}

AlertEvaluationOutcome evaluateTrendFlip({
  required AlertRule rule,
  required RegimeDirection? currentDirection,
  required DateTime now,
}) {
  return _edgeTrigger(rule: rule, nextConditionMet: trendFlipConditionMet(rule, currentDirection), now: now);
}

/// [AlertRuleKind.pnlThreshold]: [currentPnl] (a symbol/side's net P&L, from
/// Phase 2's `PositionSideAverage.netPnl`) at or beyond [AlertRule.threshold]
/// in [AlertRule.direction].
bool pnlThresholdConditionMet(AlertRule rule, double currentPnl) {
  return rule.direction == AlertDirection.up ? currentPnl >= rule.threshold : currentPnl <= rule.threshold;
}

AlertEvaluationOutcome evaluatePnlThreshold({
  required AlertRule rule,
  required double currentPnl,
  required DateTime now,
}) {
  return _edgeTrigger(rule: rule, nextConditionMet: pnlThresholdConditionMet(rule, currentPnl), now: now);
}

/// Dispatches to the right evaluate* function for [rule.kind]. Returns null
/// when the reading the rule needs isn't available yet (e.g. a priceCross
/// rule before any TICK has arrived for its symbol) -- the caller must leave
/// the rule's persisted state untouched in that case, not treat a missing
/// reading as "condition false".
AlertEvaluationOutcome? evaluateAlertRule({
  required AlertRule rule,
  required DateTime now,
  double? currentPrice,
  RegimeDirection? currentRegimeDirection,
  double? currentPnl,
}) {
  switch (rule.kind) {
    case AlertRuleKind.priceCross:
      if (currentPrice == null) return null;
      return evaluatePriceCross(rule: rule, currentPrice: currentPrice, now: now);
    case AlertRuleKind.percentMove:
      if (currentPrice == null) return null;
      return evaluatePercentMove(rule: rule, currentPrice: currentPrice, now: now);
    case AlertRuleKind.trendFlip:
      return evaluateTrendFlip(rule: rule, currentDirection: currentRegimeDirection, now: now);
    case AlertRuleKind.pnlThreshold:
      if (currentPnl == null) return null;
      return evaluatePnlThreshold(rule: rule, currentPnl: currentPnl, now: now);
  }
}
