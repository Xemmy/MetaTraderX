import 'package:android_app/core/models/deploy_strategy_martingale.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DeployStrategyMartingalePayload base({bool trailingStop = false}) {
    return DeployStrategyMartingalePayload(
      deployId: 'd1',
      symbol: 'EURUSD',
      direction: 'BUY',
      entryPrice: 1.085,
      totalRiskPercent: 2,
      lotMultiplier: 1.5,
      maxSteps: 4,
      stepDistancePips: 20,
      slDistancePips: 15,
      takeProfitPips: 10,
      trailingStop: trailingStop,
    );
  }

  group('DeployStrategyMartingalePayload', () {
    test('sends every required field', () {
      final json = base().toJson();

      expect(json['deployId'], 'd1');
      expect(json['symbol'], 'EURUSD');
      expect(json['direction'], 'BUY');
      expect(json['entryPrice'], 1.085);
      expect(json['totalRiskPercent'], 2);
      expect(json['lotMultiplier'], 1.5);
      expect(json['maxSteps'], 4);
      expect(json['stepDistancePips'], 20);
      expect(json['slDistancePips'], 15);
      expect(json['takeProfitPips'], 10);
    });

    // Matches the convention every other deploy model here follows: the flag
    // is sent only when true, never as `false`.
    test('omits trailingStop when off and sends true when on', () {
      expect(base().toJson().containsKey('trailingStop'), isFalse);
      expect(base(trailingStop: true).toJson()['trailingStop'], isTrue);
    });

    // The bridge schema has no lotMultiplier-equivalent-free path here --
    // this documents that DEPLOY_STRATEGY_MARTINGALE always carries one,
    // unlike its DEPLOY_STRATEGY_DCA sibling which never does.
    test('always includes lotMultiplier, unlike DCA', () {
      expect(base().toJson().containsKey('lotMultiplier'), isTrue);
    });

    test('matches the full expected wire shape with nothing extra', () {
      expect(base().toJson(), {
        'deployId': 'd1',
        'symbol': 'EURUSD',
        'direction': 'BUY',
        'entryPrice': 1.085,
        'totalRiskPercent': 2,
        'lotMultiplier': 1.5,
        'maxSteps': 4,
        'stepDistancePips': 20,
        'slDistancePips': 15,
        'takeProfitPips': 10,
      });
    });
  });
}
