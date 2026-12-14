import 'package:android_app/core/utils/risk_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RiskCalculator.calculateLotSize', () {
    test('computes risk amount and lot size for a typical trade', () {
      // $10,000 account, 1% risk = $100. SL = 200 points, tick value $1/point
      // per 1.0 lot -> raw lot size = 100 / (200 * 1) = 0.5.
      final result = RiskCalculator.calculateLotSize(
        accountValue: 10000,
        riskPercent: 1.0,
        stopLossPoints: 200,
        tickValue: 1.0,
      );

      expect(result.riskAmount, 100.0);
      expect(result.rawLotSize, 0.5);
      expect(result.lotSize, 0.5);
      expect(result.isBelowBrokerMinimum, isFalse);
      expect(result.isAboveBrokerMaximum, isFalse);
    });

    test('floors to the lot step instead of rounding', () {
      // raw = 100 / (300 * 1) = 0.3333... -> floored to 0.33 at a 0.01 step.
      final result = RiskCalculator.calculateLotSize(
        accountValue: 10000,
        riskPercent: 1.0,
        stopLossPoints: 300,
        tickValue: 1.0,
      );

      expect(result.lotSize, 0.33);
    });

    test('clamps up to the broker minimum and flags it', () {
      final result = RiskCalculator.calculateLotSize(
        accountValue: 100,
        riskPercent: 0.5,
        stopLossPoints: 500,
        tickValue: 10.0,
        minLot: 0.01,
      );

      expect(result.isBelowBrokerMinimum, isTrue);
      expect(result.lotSize, 0.01);
    });

    test('clamps down to the broker maximum and flags it', () {
      final result = RiskCalculator.calculateLotSize(
        accountValue: 10000000,
        riskPercent: 2.0,
        stopLossPoints: 10,
        tickValue: 1.0,
        maxLot: 100.0,
      );

      expect(result.isAboveBrokerMaximum, isTrue);
      expect(result.lotSize, 100.0);
    });

    test('rejects non-positive inputs', () {
      expect(
        () => RiskCalculator.calculateLotSize(
          accountValue: 0,
          riskPercent: 1,
          stopLossPoints: 100,
          tickValue: 1,
        ),
        throwsArgumentError,
      );
      expect(
        () => RiskCalculator.calculateLotSize(
          accountValue: 1000,
          riskPercent: 1,
          stopLossPoints: -10,
          tickValue: 1,
        ),
        throwsArgumentError,
      );
    });
  });

  group('RiskCalculator.floorToStep', () {
    test('avoids floating point drift (e.g. 0.07 / 0.01)', () {
      expect(RiskCalculator.floorToStep(0.07, 0.01), 0.07);
      expect(RiskCalculator.floorToStep(0.789, 0.01), 0.78);
      expect(RiskCalculator.floorToStep(0, 0.01), 0);
    });
  });

  group('RiskCalculator.calculateRiskRewardRatio', () {
    test('computes a 2:1 reward-to-risk for a BUY', () {
      final ratio = RiskCalculator.calculateRiskRewardRatio(entry: 1.1000, stopLoss: 1.0950, takeProfit: 1.1100);
      expect(ratio, closeTo(2.0, 1e-9));
    });

    test('computes the same ratio for a SELL (distances, not direction, drive it)', () {
      final ratio = RiskCalculator.calculateRiskRewardRatio(entry: 1.1000, stopLoss: 1.1050, takeProfit: 1.0900);
      expect(ratio, closeTo(2.0, 1e-9));
    });

    test('returns null when no take profit is set yet', () {
      expect(RiskCalculator.calculateRiskRewardRatio(entry: 1.1000, stopLoss: 1.0950, takeProfit: null), isNull);
    });

    test('returns null when the stop loss sits exactly on entry (zero risk distance)', () {
      expect(RiskCalculator.calculateRiskRewardRatio(entry: 1.1000, stopLoss: 1.1000, takeProfit: 1.1100), isNull);
    });
  });

  group('RiskCalculator tick math (mirrors the EA MoneyPerLotAtDistance)', () {
    test('5-digit FX: a 200-pip stop is 2000 ticks, not 200', () {
      // EURUSD: point = tickSize = 0.00001, pipSize = 0.0001.
      expect(RiskCalculator.ticksForPriceDistance(distance: 0.0200, tickSize: 0.00001), closeTo(2000, 1e-6));
    });

    test('3-digit JPY: 0.300 price distance is 300 ticks of 0.001', () {
      expect(RiskCalculator.ticksForPriceDistance(distance: 0.300, tickSize: 0.001), closeTo(300, 1e-6));
    });

    test('XAUUSD: tickSize can differ from point', () {
      // A $5.00 stop on a symbol quoted to 0.01 with a 0.05 tick is 100 ticks.
      expect(RiskCalculator.ticksForPriceDistance(distance: 5.00, tickSize: 0.05, point: 0.01), closeTo(100, 1e-6));
    });

    test('falls back to point when the EA reports no tick size', () {
      expect(RiskCalculator.ticksForPriceDistance(distance: 0.0200, tickSize: 0, point: 0.00001), closeTo(2000, 1e-6));
      expect(() => RiskCalculator.ticksForPriceDistance(distance: 0.02, tickSize: 0), throwsArgumentError);
    });

    test('sizing from ticks gives the EA lot: \$100 over a 200-pip EURUSD stop is 0.05 lots', () {
      final ticks = RiskCalculator.ticksForPriceDistance(distance: 0.0200, tickSize: 0.00001);
      final result = RiskCalculator.calculateLotSize(
        accountValue: 10000,
        riskPercent: 1,
        stopLossPoints: ticks,
        tickValue: 1.0, // \$1 per 0.00001 move per 1.0 lot
      );
      expect(result.lotSize, closeTo(0.05, 1e-9));
    });

    test('moneyAtStop is ticks x tickValue x lots', () {
      expect(
        RiskCalculator.moneyAtStop(lots: 0.05, distance: 0.0200, tickSize: 0.00001, tickValue: 1.0),
        closeTo(100, 1e-6),
      );
    });
  });
}
