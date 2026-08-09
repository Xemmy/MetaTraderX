import 'package:android_app/core/models/deploy_strategy_trend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DeployStrategyTrendPayload base({
    int? entryPeriod,
    int? exitPeriod,
    double? atrStopMultiple,
    double? breakoutBufferAtr,
    int? maxUnits,
    double? minAdx,
    bool trailingStop = false,
  }) {
    return DeployStrategyTrendPayload(
      deployId: 'd1',
      symbol: 'EURUSD',
      totalRiskPercent: 1,
      entryPeriod: entryPeriod,
      exitPeriod: exitPeriod,
      atrStopMultiple: atrStopMultiple,
      breakoutBufferAtr: breakoutBufferAtr,
      maxUnits: maxUnits,
      minAdx: minAdx,
      trailingStop: trailingStop,
    );
  }

  group('DeployStrategyTrendPayload', () {
    test('always sends the three required fields', () {
      final json = base().toJson();

      expect(json['deployId'], 'd1');
      expect(json['symbol'], 'EURUSD');
      expect(json['totalRiskPercent'], 1);
    });

    // The bridge schema is additionalProperties:false and every tuning field
    // is optional, so sending an explicit null would be rejected -- an unset
    // field has to be absent from the map entirely.
    test('omits every optional tuning key when unset', () {
      final json = base().toJson();

      expect(json.containsKey('entryPeriod'), isFalse);
      expect(json.containsKey('exitPeriod'), isFalse);
      expect(json.containsKey('atrStopMultiple'), isFalse);
      expect(json.containsKey('breakoutBufferAtr'), isFalse);
      expect(json.containsKey('maxUnits'), isFalse);
      expect(json.containsKey('minAdx'), isFalse);
    });

    test('includes each tuning key once set', () {
      final json = base(
        entryPeriod: 20,
        exitPeriod: 10,
        atrStopMultiple: 2,
        breakoutBufferAtr: 0.1,
        maxUnits: 4,
        minAdx: 25,
      ).toJson();

      expect(json['entryPeriod'], 20);
      expect(json['exitPeriod'], 10);
      expect(json['atrStopMultiple'], 2);
      expect(json['breakoutBufferAtr'], 0.1);
      expect(json['maxUnits'], 4);
      expect(json['minAdx'], 25);
    });

    // Matches the convention every other deploy model here follows: the flag
    // is sent only when true, never as `false`.
    test('omits trailingStop when off and sends true when on', () {
      expect(base().toJson().containsKey('trailingStop'), isFalse);
      expect(base(trailingStop: true).toJson()['trailingStop'], isTrue);
    });

    test('keeps a breakoutBufferAtr of exactly 0 (the textbook no-buffer rule is not "unset")', () {
      final json = base(breakoutBufferAtr: 0).toJson();

      expect(json.containsKey('breakoutBufferAtr'), isTrue);
      expect(json['breakoutBufferAtr'], 0);
    });

    // There is no take-profit in this strategy by design (see
    // mt5_ea/StrategyTrend.mqh). The bridge schema is additionalProperties:
    // false, so a TP key added here later would be rejected on the wire
    // rather than silently ignored -- this test documents the intent at the
    // model layer too.
    test('emits no take-profit key', () {
      final json = base(
        entryPeriod: 20,
        exitPeriod: 10,
        atrStopMultiple: 2,
        maxUnits: 4,
        trailingStop: true,
      ).toJson();

      expect(json.keys.any((k) => k.toLowerCase().contains('takeprofit')), isFalse);
      expect(json.keys.any((k) => k.toLowerCase() == 'tp'), isFalse);
    });
  });
}
