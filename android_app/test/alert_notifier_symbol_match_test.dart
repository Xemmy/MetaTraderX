import 'package:android_app/core/models/alert_rule.dart';
import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/market_regime.dart';
import 'package:android_app/core/models/tick.dart';
import 'package:android_app/core/notifications/alert_notifier.dart';
import 'package:android_app/core/settings/alert_rules_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// [AlertEvaluationController] had no direct coverage at all, which is how a
/// symbol-matching asymmetry survived: price and trend rules matched their
/// symbol case-insensitively, while pnlThreshold rules did an exact-case map
/// lookup and so silently never fired on a spelling a priceCross rule on the
/// same symbol would have survived.
class _RecordingNotificationService extends AlertNotificationService {
  final fired = <String>[];

  @override
  Future<void> notifyRuleFired(AlertRule rule, String message) async {
    fired.add(rule.id);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  AlertRule rule({
    required String symbol,
    required AlertRuleKind kind,
    required double threshold,
    AlertDirection direction = AlertDirection.down,
  }) {
    return AlertRule(
      id: '$kind-$symbol',
      symbol: symbol,
      kind: kind,
      direction: direction,
      threshold: threshold,
      createdAt: DateTime(2026, 1, 1),
    );
  }

  BasketPosition position(String symbol, double pnl) => BasketPosition(
        ticket: 1,
        orderId: 'o',
        tranche: 'A-Scalp',
        symbol: symbol,
        floatingPnl: pnl,
        swap: 0,
        commission: 0,
      );

  /// Builds a controller over a rules notifier seeded with [rules].
  (AlertEvaluationController, _RecordingNotificationService, AlertRulesNotifier) harness(
    List<AlertRule> rules,
  ) {
    final notifier = AlertRulesNotifier(AlertRulesRepository());
    for (final r in rules) {
      notifier.addRule(r);
    }
    final service = _RecordingNotificationService();
    return (
      AlertEvaluationController(
        rulesNotifier: notifier,
        notificationService: service,
        alertsEnabled: () => true,
      ),
      service,
      notifier,
    );
  }

  test('a pnlThreshold rule fires on a differently-cased symbol', () {
    final (controller, service, _) = harness([
      rule(symbol: 'xauusd', kind: AlertRuleKind.pnlThreshold, threshold: -100),
    ]);

    controller.onPositionsUpdated([position('XAUUSD', -150)]);

    expect(service.fired, ['AlertRuleKind.pnlThreshold-xauusd']);
  });

  test('a priceCross rule fires on a differently-cased symbol, as it always did', () {
    final (controller, service, _) = harness([
      rule(symbol: 'xauusd', kind: AlertRuleKind.priceCross, threshold: 2000),
    ]);

    controller.onTick(
      const TickPayload(symbol: 'XAUUSD', bid: 1990, ask: 1990.4, spreadPoints: 40, timestamp: 0),
    );

    expect(service.fired, ['AlertRuleKind.priceCross-xauusd']);
  });

  test('a pnlThreshold rule still ignores a symbol it does not name', () {
    final (controller, service, _) = harness([
      rule(symbol: 'XAUUSD', kind: AlertRuleKind.pnlThreshold, threshold: -100),
    ]);

    controller.onPositionsUpdated([position('EURUSD', -500)]);

    expect(service.fired, isEmpty);
  });

  test('legs on one symbol are summed regardless of how each is spelled', () {
    final (controller, service, _) = harness([
      rule(symbol: 'XAUUSD', kind: AlertRuleKind.pnlThreshold, threshold: -100),
    ]);

    // Neither leg alone clears the threshold; together they do. Keying the
    // running total on the raw spelling would have split them into two
    // buckets and fired on neither.
    controller.onPositionsUpdated([position('XAUUSD', -60), position('xauusd', -60)]);

    expect(service.fired, ['AlertRuleKind.pnlThreshold-XAUUSD']);
  });

  test('a trend rule fires when the regime flips to the direction it watches', () {
    final (controller, service, _) = harness([
      rule(
        symbol: 'xauusd',
        kind: AlertRuleKind.trendFlip,
        threshold: 0,
        direction: AlertDirection.up,
      ),
    ]);

    controller.onMarketRegime(const MarketRegimeStatus(
      symbol: 'XAUUSD',
      regime: MarketRegime.trending,
      adx: 30,
      atr: 1,
      smaSlopePips: 5,
      timestamp: 0,
      direction: RegimeDirection.up,
    ));

    expect(service.fired, ['AlertRuleKind.trendFlip-xauusd']);
  });
}
