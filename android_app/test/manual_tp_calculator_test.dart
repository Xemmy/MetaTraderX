import 'package:android_app/core/models/ea_config.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/manual_risk_sl_calculator.dart';
import 'package:android_app/core/utils/manual_tp_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

// Gold: 1 lot = $100 per $1 move -> tickValue 1.0 per 0.01 tick. 2-digit
// quote, so a pip is one point (0.01), as the EA's PipSize() has it.
ManualTpResult? gold(
  List<ManualRiskLeg> legs, {
  OrderSide side = OrderSide.buy,
  ManualTpMode mode = ManualTpMode.money,
  double value = 20,
}) =>
    ManualTpCalculator.compute(
      legs: legs,
      side: side,
      mode: mode,
      value: value,
      tickValue: 1.0,
      tickSize: 0.01,
      pipSize: 0.01,
    );

void main() {
  group('MONEY mode', () {
    test('one leg: the TP where the trade makes the target', () {
      final result = gold([const ManualRiskLeg(volume: 0.10, openPrice: 2350)])!;
      expect(result.takeProfit, 2352.00);
      expect(result.targetMoney, closeTo(20, 1e-9));
    });

    test('adding lots pulls the shared TP closer, and the group still makes the target', () {
      final result = gold(const [
        ManualRiskLeg(volume: 0.10, openPrice: 2350),
        ManualRiskLeg(volume: 0.10, openPrice: 2340),
      ])!;
      expect(result.avgEntry, closeTo(2345, 1e-9));
      expect(result.takeProfit, 2346.00);
      expect(result.targetMoney, closeTo(20, 1e-9));
    });

    test('SELL sits below the average entry', () {
      final result = gold([const ManualRiskLeg(volume: 0.10, openPrice: 2350)], side: OrderSide.sell)!;
      expect(result.takeProfit, 2348.00);
    });

    test('rounds to the tick on the far side, so profit is never below the target', () {
      // $10 on 0.03 lots = 3.3333 price units.
      final buy = gold([const ManualRiskLeg(volume: 0.03, openPrice: 2350)], value: 10)!;
      expect(buy.takeProfit, 2353.34);
      expect(buy.targetMoney, greaterThanOrEqualTo(10));
      final sell = gold([const ManualRiskLeg(volume: 0.03, openPrice: 2350)], side: OrderSide.sell, value: 10)!;
      expect(sell.takeProfit, 2346.66);
      expect(sell.targetMoney, greaterThanOrEqualTo(10));
    });
  });

  group('PIPS mode', () {
    test('distance in pips from the average entry, independent of lots', () {
      final one = gold([const ManualRiskLeg(volume: 0.10, openPrice: 2350)], mode: ManualTpMode.pips, value: 150)!;
      expect(one.takeProfit, 2351.50);
      final two = gold(const [
        ManualRiskLeg(volume: 0.10, openPrice: 2350),
        ManualRiskLeg(volume: 0.30, openPrice: 2346),
      ], mode: ManualTpMode.pips, value: 150)!;
      expect(two.avgEntry, closeTo(2347, 1e-9));
      expect(two.takeProfit, 2348.50);
    });

    test('a 5-digit forex pip is ten points', () {
      final result = ManualTpCalculator.compute(
        legs: const [ManualRiskLeg(volume: 1, openPrice: 1.08500)],
        side: OrderSide.sell,
        mode: ManualTpMode.pips,
        value: 20,
        tickValue: 1.0,
        tickSize: 0.00001,
        pipSize: 0.0001,
      )!;
      expect(result.takeProfit, 1.08300);
    });
  });

  test('nothing to compute', () {
    expect(gold(const []), isNull);
    expect(gold([const ManualRiskLeg(volume: 0.1, openPrice: 2350)], value: 0), isNull);
    expect(gold([const ManualRiskLeg(volume: 0, openPrice: 2350)]), isNull);
    // A SELL target below a zero price is unreachable.
    expect(gold([const ManualRiskLeg(volume: 0.01, openPrice: 1)], side: OrderSide.sell, value: 50), isNull);
  });

  group('isBeyondPrice', () {
    test('BUY: TP must be above bid plus the stops level', () {
      expect(ManualTpCalculator.isBeyondPrice(
          takeProfit: 2352, side: OrderSide.buy, bid: 2350, ask: 2350.2, point: 0.01), isFalse);
      expect(ManualTpCalculator.isBeyondPrice(
          takeProfit: 2352, side: OrderSide.buy, bid: 2353, ask: 2353.2, point: 0.01), isTrue);
      expect(ManualTpCalculator.isBeyondPrice(
          takeProfit: 2352, side: OrderSide.buy, bid: 2351.5, ask: 2351.7, point: 0.01, stopsLevelPoints: 100), isTrue);
    });

    test('SELL: TP must be below ask minus the stops level', () {
      expect(ManualTpCalculator.isBeyondPrice(
          takeProfit: 2348, side: OrderSide.sell, bid: 2349.8, ask: 2350, point: 0.01), isFalse);
      expect(ManualTpCalculator.isBeyondPrice(
          takeProfit: 2348, side: OrderSide.sell, bid: 2347, ask: 2347.2, point: 0.01), isTrue);
    });
  });
}
