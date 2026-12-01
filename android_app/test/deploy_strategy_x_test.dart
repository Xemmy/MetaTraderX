import 'package:android_app/core/models/deploy_strategy_x.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DeployStrategyXPayload base({
    double? gridTpPercent,
    double? gridTrailArmPercent,
    double? gridTrailGiveBackPercent,
    int? gridCycles,
    bool? autoRecenter,
  }) {
    return DeployStrategyXPayload(
      deployId: 'd1',
      symbol: 'EURUSD',
      direction: OrderSide.buy,
      rangeStart: 1.10,
      rangeEnd: 1.09,
      gridLevels: 5,
      outerSL: 1.08,
      totalRiskPercent: 2,
      gridTpPercent: gridTpPercent,
      gridTrailArmPercent: gridTrailArmPercent,
      gridTrailGiveBackPercent: gridTrailGiveBackPercent,
      gridCycles: gridCycles,
      autoRecenter: autoRecenter,
    );
  }

  group('DeployStrategyXPayload Scalp Grid fields', () {
    // The bridge schema is additionalProperties:false and every Scalp Grid
    // field is optional, so sending an explicit null would be rejected --
    // an unset field has to be absent from the map entirely.
    test('omits every profit-cycle key when unset', () {
      final json = base().toJson();

      expect(json.containsKey('gridTpPercent'), isFalse);
      expect(json.containsKey('gridTrailArmPercent'), isFalse);
      expect(json.containsKey('gridTrailGiveBackPercent'), isFalse);
      expect(json.containsKey('gridCycles'), isFalse);
      expect(json.containsKey('autoRecenter'), isFalse);
    });

    test('serializes a fully specified profit cycle', () {
      final json = base(
        gridTpPercent: 0.25,
        gridTrailArmPercent: 0.15,
        gridTrailGiveBackPercent: 40,
        gridCycles: 3,
        autoRecenter: true,
      ).toJson();

      expect(json['gridTpPercent'], 0.25);
      expect(json['gridTrailArmPercent'], 0.15);
      expect(json['gridTrailGiveBackPercent'], 40);
      expect(json['gridCycles'], 3);
      expect(json['autoRecenter'], true);
    });

    test('serializes autoRecenter: false as an explicit false, not an omission', () {
      expect(base(autoRecenter: false).toJson()['autoRecenter'], false);
    });

    test('withOverrideGuard carries the profit cycle through', () {
      final json = base(gridTpPercent: 0.25, gridCycles: 3, autoRecenter: true)
          .withOverrideGuard('MARKET_REGIME_TRENDING')
          .toJson();

      expect(json['overrideGuard'], 'MARKET_REGIME_TRENDING');
      expect(json['gridTpPercent'], 0.25);
      expect(json['gridCycles'], 3);
      expect(json['autoRecenter'], true);
    });

    test('a payload without the new fields still serializes exactly as before', () {
      expect(base().toJson(), {
        'deployId': 'd1',
        'symbol': 'EURUSD',
        'direction': 'BUY',
        'rangeStart': 1.10,
        'rangeEnd': 1.09,
        'gridLevels': 5,
        'outerSL': 1.08,
        'totalRiskPercent': 2,
      });
    });
  });
  group('DeployStrategyXPayload fixed-lot fields', () {
    DeployStrategyXPayload fixed({double? lotPerLevel, int? tpParts, GridRiskTier? riskTier}) => DeployStrategyXPayload(
          deployId: 'd2',
          symbol: 'XAUUSD',
          direction: OrderSide.buy,
          rangeStart: 3607,
          rangeEnd: 3602,
          gridLevels: 9,
          outerSL: 3594,
          totalRiskPercent: 50,
          lotPerLevel: lotPerLevel,
          tpParts: tpParts,
          riskTier: riskTier,
        );

    test('carries the lot, the four parts and the tier on the wire', () {
      final json = fixed(lotPerLevel: 0.05, tpParts: 4, riskTier: GridRiskTier.half).toJson();
      expect(json['lotPerLevel'], 0.05);
      expect(json['tpParts'], 4);
      expect(json['riskTier'], 'HALF');
    });

    test('omits every fixed-lot key when unset (the schema rejects null)', () {
      final json = fixed().toJson();
      expect(json.containsKey('lotPerLevel'), isFalse);
      expect(json.containsKey('tpParts'), isFalse);
      expect(json.containsKey('riskTier'), isFalse);
    });

    test('keeps the fixed-lot fields through a Trade Anyway re-send', () {
      final json = fixed(lotPerLevel: 0.05, tpParts: 4, riskTier: GridRiskTier.full)
          .withOverrideGuard('MARKET_REGIME_TRENDING')
          .toJson();
      expect(json['lotPerLevel'], 0.05);
      expect(json['tpParts'], 4);
      expect(json['riskTier'], 'FULL');
      expect(json['overrideGuard'], 'MARKET_REGIME_TRENDING');
    });

    test('maps each tier to its exact percent', () {
      expect(GridRiskTier.half.percent, 50);
      expect(GridRiskTier.full.percent, 100);
    });
  });
}
