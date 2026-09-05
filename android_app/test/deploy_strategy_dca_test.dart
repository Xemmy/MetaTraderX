import 'package:android_app/core/models/deploy_strategy_dca.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DeployStrategyDcaPayload base({bool trailingStop = false}) {
    return DeployStrategyDcaPayload(
      deployId: 'd1',
      symbol: 'EURUSD',
      direction: 'BUY',
      entryPrice: 1.085,
      totalRiskPercent: 2,
      maxAdds: 5,
      stepDistancePips: 20,
      slDistancePips: 30,
      takeProfitPips: 10,
      trailingStop: trailingStop,
    );
  }

  group('DeployStrategyDcaPayload', () {
    test('sends every required field', () {
      final json = base().toJson();

      expect(json['deployId'], 'd1');
      expect(json['symbol'], 'EURUSD');
      expect(json['direction'], 'BUY');
      expect(json['entryPrice'], 1.085);
      expect(json['totalRiskPercent'], 2);
      expect(json['maxAdds'], 5);
      expect(json['stepDistancePips'], 20);
      expect(json['slDistancePips'], 30);
      expect(json['takeProfitPips'], 10);
    });

    // Matches the convention every other deploy model here follows: the flag
    // is sent only when true, never as `false`.
    test('omits trailingStop when off and sends true when on', () {
      expect(base().toJson().containsKey('trailingStop'), isFalse);
      expect(base(trailingStop: true).toJson()['trailingStop'], isTrue);
    });

    // DCA legs are never multiplied, by construction -- this documents that
    // the model has no way to even produce a lotMultiplier key, unlike its
    // DEPLOY_STRATEGY_MARTINGALE sibling which always sends one.
    test('never emits a lotMultiplier key', () {
      expect(base().toJson().containsKey('lotMultiplier'), isFalse);
    });

    test('matches the full expected wire shape with nothing extra', () {
      expect(base().toJson(), {
        'deployId': 'd1',
        'symbol': 'EURUSD',
        'direction': 'BUY',
        'entryPrice': 1.085,
        'totalRiskPercent': 2,
        'maxAdds': 5,
        'stepDistancePips': 20,
        'slDistancePips': 30,
        'takeProfitPips': 10,
      });
    });
  });
}
