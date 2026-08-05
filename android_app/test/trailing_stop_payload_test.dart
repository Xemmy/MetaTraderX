import 'package:android_app/core/models/deploy_strategy_x.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DeployStrategyXPayload build({bool trailingStop = false}) => DeployStrategyXPayload(
        deployId: 'deploy-1',
        symbol: 'XAUUSD',
        direction: OrderSide.buy,
        rangeStart: 4039.0,
        rangeEnd: 4046.797,
        gridLevels: 5,
        outerSL: 4030.0,
        totalRiskPercent: 2.0,
        trailingStop: trailingStop,
      );

  group('DeployStrategyXPayload.trailingStop', () {
    test('is omitted from the wire when off', () {
      // Absent rather than `false`, so an older EA build that does not know
      // the field behaves exactly as it did before this existed.
      expect(build().toJson().containsKey('trailingStop'), isFalse);
    });

    test('is sent when armed', () {
      expect(build(trailingStop: true).toJson()['trailingStop'], isTrue);
    });

    test('survives withOverrideGuard, so Trade Anyway keeps the trail armed', () {
      // Regression guard: the retry rebuilds the payload field by field, and
      // dropping the trail there would silently disarm it on every override.
      final retried = build(trailingStop: true).withOverrideGuard('MARKET_REGIME_TRENDING');
      expect(retried.trailingStop, isTrue);
      expect(retried.toJson()['trailingStop'], isTrue);
      expect(retried.toJson()['overrideGuard'], 'MARKET_REGIME_TRENDING');
    });
  });
}
