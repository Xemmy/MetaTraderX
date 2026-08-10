import 'package:android_app/core/models/alert_rule.dart';
import 'package:android_app/core/models/market_regime.dart';
import 'package:android_app/core/utils/alert_evaluator.dart';
import 'package:flutter_test/flutter_test.dart';

AlertRule rule({
  AlertRuleKind kind = AlertRuleKind.priceCross,
  AlertDirection direction = AlertDirection.up,
  double threshold = 100,
  double? anchorPrice,
  bool enabled = true,
  bool oneShot = false,
  Duration cooldown = const Duration(minutes: 5),
  bool conditionMet = false,
  DateTime? lastFiredAt,
}) {
  return AlertRule(
    id: 'r1',
    symbol: 'EURUSD',
    kind: kind,
    direction: direction,
    threshold: threshold,
    anchorPrice: anchorPrice,
    enabled: enabled,
    oneShot: oneShot,
    cooldown: cooldown,
    conditionMet: conditionMet,
    createdAt: DateTime(2026, 1, 1),
    lastFiredAt: lastFiredAt,
  );
}

void main() {
  final now = DateTime(2026, 8, 10, 12);

  group('evaluatePriceCross', () {
    test('fires once on the crossing tick, not on every tick price stays past it', () {
      final r = rule(threshold: 100, direction: AlertDirection.up);

      final first = evaluatePriceCross(rule: r, currentPrice: 100.5, now: now);
      expect(first.conditionMet, isTrue);
      expect(first.fired, isTrue);

      // Price resting past the level on the next tick: conditionMet was
      // already true, so this is not a false->true transition.
      final rearmed = r.copyWith(conditionMet: first.conditionMet, lastFiredAt: now);
      final second = evaluatePriceCross(rule: rearmed, currentPrice: 100.6, now: now.add(const Duration(seconds: 1)));
      expect(second.fired, isFalse);
    });

    test('re-arms only after the condition goes false again', () {
      final armed = rule(threshold: 100, direction: AlertDirection.up, conditionMet: true, lastFiredAt: now);

      // Price still above the threshold -- condition remains true, no edge.
      final stillAbove = evaluatePriceCross(rule: armed, currentPrice: 100.2, now: now.add(const Duration(minutes: 10)));
      expect(stillAbove.fired, isFalse);

      // Price drops back below -- condition clears.
      final cleared = armed.copyWith(conditionMet: false);
      final below = evaluatePriceCross(rule: cleared, currentPrice: 99.0, now: now.add(const Duration(minutes: 10)));
      expect(below.conditionMet, isFalse);
      expect(below.fired, isFalse);

      // Crosses again after the cooldown -- fires.
      final rearmedRule = cleared.copyWith(conditionMet: false, lastFiredAt: now);
      final refired = evaluatePriceCross(
        rule: rearmedRule,
        currentPrice: 100.3,
        now: now.add(const Duration(minutes: 10)),
      );
      expect(refired.fired, isTrue);
    });

    test('cooldown blocks an immediate re-fire even across a genuine re-arm', () {
      final r = rule(
        threshold: 100,
        direction: AlertDirection.up,
        conditionMet: false,
        lastFiredAt: now,
        cooldown: const Duration(minutes: 5),
      );
      final outcome = evaluatePriceCross(rule: r, currentPrice: 100.5, now: now.add(const Duration(minutes: 1)));
      expect(outcome.conditionMet, isTrue);
      expect(outcome.fired, isFalse, reason: 'cooldown has not elapsed yet');
    });

    test('a disabled rule never fires even when the condition is met', () {
      final r = rule(threshold: 100, direction: AlertDirection.up, enabled: false);
      final outcome = evaluatePriceCross(rule: r, currentPrice: 105, now: now);
      expect(outcome.fired, isFalse);
    });

    test('down direction crosses at or below the threshold', () {
      final r = rule(threshold: 100, direction: AlertDirection.down);
      final outcome = evaluatePriceCross(rule: r, currentPrice: 99.9, now: now);
      expect(outcome.conditionMet, isTrue);
      expect(outcome.fired, isTrue);
    });
  });

  group('evaluatePercentMove', () {
    test('measures from the stored anchor, not the current price', () {
      final r = rule(
        kind: AlertRuleKind.percentMove,
        direction: AlertDirection.up,
        threshold: 1.0,
        anchorPrice: 100.0,
      );
      // +1% from the anchor is 101.0.
      final below = evaluatePercentMove(rule: r, currentPrice: 100.5, now: now);
      expect(below.conditionMet, isFalse);

      final at = evaluatePercentMove(rule: r, currentPrice: 101.0, now: now);
      expect(at.conditionMet, isTrue);
      expect(at.fired, isTrue);
    });

    test('a later anchor read does not change what the rule already stored', () {
      final r = rule(kind: AlertRuleKind.percentMove, direction: AlertDirection.up, threshold: 1.0, anchorPrice: 200.0);
      // +1% from 200 is 202 -- 101 (which would satisfy a 100-anchored rule)
      // must not satisfy this one.
      final outcome = evaluatePercentMove(rule: r, currentPrice: 101.0, now: now);
      expect(outcome.conditionMet, isFalse);
    });

    test('down direction measures a fall from the anchor', () {
      final r = rule(kind: AlertRuleKind.percentMove, direction: AlertDirection.down, threshold: 2.0, anchorPrice: 100.0);
      final outcome = evaluatePercentMove(rule: r, currentPrice: 97.5, now: now);
      expect(outcome.conditionMet, isTrue);
    });
  });

  group('evaluateTrendFlip', () {
    test('fires on the transition, not on every candle of an ongoing trend', () {
      final r = rule(kind: AlertRuleKind.trendFlip, direction: AlertDirection.up);

      final flip = evaluateTrendFlip(rule: r, currentDirection: RegimeDirection.up, now: now);
      expect(flip.conditionMet, isTrue);
      expect(flip.fired, isTrue);

      // Trend stays UP for several more candles -- conditionMet was already
      // true, so no further fire.
      final stillUp = r.copyWith(conditionMet: true, lastFiredAt: now);
      final ongoing = evaluateTrendFlip(rule: stillUp, currentDirection: RegimeDirection.up, now: now.add(const Duration(minutes: 30)));
      expect(ongoing.fired, isFalse);
    });

    test('a null regime direction (no reading yet) never satisfies the condition', () {
      final r = rule(kind: AlertRuleKind.trendFlip, direction: AlertDirection.up);
      final outcome = evaluateTrendFlip(rule: r, currentDirection: null, now: now);
      expect(outcome.conditionMet, isFalse);
      expect(outcome.fired, isFalse);
    });

    test('flipping to the opposite direction does not satisfy a rule targeting the other', () {
      final r = rule(kind: AlertRuleKind.trendFlip, direction: AlertDirection.up);
      final outcome = evaluateTrendFlip(rule: r, currentDirection: RegimeDirection.down, now: now);
      expect(outcome.conditionMet, isFalse);
    });
  });

  group('evaluatePnlThreshold', () {
    test('fires when net P&L crosses the threshold', () {
      final r = rule(kind: AlertRuleKind.pnlThreshold, direction: AlertDirection.down, threshold: -50);
      final outcome = evaluatePnlThreshold(rule: r, currentPnl: -60, now: now);
      expect(outcome.conditionMet, isTrue);
      expect(outcome.fired, isTrue);
    });
  });

  group('evaluateAlertRule dispatch', () {
    test('returns null when the reading a rule needs is not available yet', () {
      final r = rule(kind: AlertRuleKind.priceCross, threshold: 100);
      final outcome = evaluateAlertRule(rule: r, now: now);
      expect(outcome, isNull);
    });

    test('routes each kind to its own evaluator', () {
      final priceRule = rule(kind: AlertRuleKind.priceCross, threshold: 100, direction: AlertDirection.up);
      expect(evaluateAlertRule(rule: priceRule, now: now, currentPrice: 101)!.fired, isTrue);

      final trendRule = rule(kind: AlertRuleKind.trendFlip, direction: AlertDirection.down);
      expect(
        evaluateAlertRule(rule: trendRule, now: now, currentRegimeDirection: RegimeDirection.down)!.fired,
        isTrue,
      );
    });
  });
}
