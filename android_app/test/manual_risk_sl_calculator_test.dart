import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/manual_risk_sl_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Manual Risk Guard's stop formula (mt5_ea/ManualRiskGuard.mqh). The EA
/// side has no test harness, so these tests are the reference for its math
/// -- keep the two in step.
void main() {
  // Gold: tick size 0.01, tick value 1.0 per lot -> $100 per $1 move per lot.
  ManualRiskSlResult? gold(List<ManualRiskLeg> legs, {OrderSide side = OrderSide.buy, double pct = 1}) =>
      ManualRiskSlCalculator.compute(
        legs: legs,
        side: side,
        balance: 10000,
        riskPercent: pct,
        tickValue: 1.0,
        tickSize: 0.01,
      );

  /// Loss in account currency if every leg stops at [sl].
  double lossAt(List<ManualRiskLeg> legs, double sl, OrderSide side) => legs.fold(
        0,
        (sum, leg) => sum + leg.volume * (side == OrderSide.buy ? leg.openPrice - sl : sl - leg.openPrice) * 100,
      );

  group('the worked example (balance 10,000, 1%)', () {
    const small = ManualRiskLeg(volume: 0.01, openPrice: 2350);
    const big = ManualRiskLeg(volume: 0.50, openPrice: 2355);

    test('0.01 lot alone: SL 100.00 away', () {
      final result = gold([small])!;
      expect(result.budgetMoney, 100);
      expect(result.avgEntry, 2350);
      expect(result.stopLoss, 2250.00);
      expect(lossAt([small], result.stopLoss, OrderSide.buy), closeTo(100, 1e-6));
    });

    test('adding 0.50 combines both into one tighter shared SL', () {
      final result = gold([small, big])!;
      expect(result.totalVolume, closeTo(0.51, 1e-12));
      expect(result.avgEntry, closeTo(2354.90196, 1e-5));
      // Raw 2352.94118 rounds UP for a buy -- the tighter side -- so the
      // loss stays at or under the budget rather than a few cents over.
      expect(result.stopLoss, 2352.95);
      final loss = lossAt([small, big], result.stopLoss, OrderSide.buy);
      expect(loss, lessThanOrEqualTo(100));
      expect(loss, closeTo(99.55, 0.01));
    });

    test('closing the 0.50 widens it back', () {
      expect(gold([small])!.stopLoss, 2250.00);
    });
  });

  test('a SELL group mirrors above the average, rounded down', () {
    const legs = [ManualRiskLeg(volume: 0.01, openPrice: 2350), ManualRiskLeg(volume: 0.50, openPrice: 2355)];
    final result = gold(legs, side: OrderSide.sell)!;
    expect(result.stopLoss, 2356.86);
    expect(lossAt(legs, result.stopLoss, OrderSide.sell), lessThanOrEqualTo(100));
  });

  test('scales with the percent', () {
    const legs = [ManualRiskLeg(volume: 0.10, openPrice: 2000)];
    expect(gold(legs, pct: 0.5)!.stopLoss, 1995.00);
    expect(gold(legs, pct: 2)!.stopLoss, 1980.00);
  });

  test('the full 0.01% - 100% range', () {
    const legs = [ManualRiskLeg(volume: 0.10, openPrice: 2000)];
    // 0.01% of 10,000 = 1.00 -> 0.10 away on 0.10 lot of gold.
    expect(gold(legs, pct: 0.01)!.stopLoss, 1999.90);
    // 100% = the whole balance -> 1000 away.
    expect(gold(legs, pct: 100)!.stopLoss, 1000.00);
    expect(gold(legs, side: OrderSide.sell, pct: 100)!.stopLoss, 3000.00);
    // 0.01 lot cannot lose 10,000 even at a zero price: no stop.
    expect(gold(const [ManualRiskLeg(volume: 0.01, openPrice: 2000)], pct: 100), isNull);
  });

  test('an FX pair with a fractional tick', () {
    // EURUSD: tick 0.00001, tick value 1.0 per lot -> 100,000 per 1.0 move.
    final result = ManualRiskSlCalculator.compute(
      legs: const [ManualRiskLeg(volume: 1.0, openPrice: 1.08500)],
      side: OrderSide.buy,
      balance: 10000,
      riskPercent: 1,
      tickValue: 1.0,
      tickSize: 0.00001,
    )!;
    expect(result.stopLoss, 1.08400);
  });

  group('nothing to compute', () {
    test('no legs, zero volume, bad inputs', () {
      expect(gold(const []), isNull);
      expect(gold(const [ManualRiskLeg(volume: 0, openPrice: 2350)]), isNull);
      expect(
        ManualRiskSlCalculator.compute(
          legs: const [ManualRiskLeg(volume: 1, openPrice: 2350)],
          side: OrderSide.buy,
          balance: 0,
          riskPercent: 1,
          tickValue: 1,
          tickSize: 0.01,
        ),
        isNull,
      );
    });

    test('a buy that cannot lose the budget even at zero', () {
      // 0.01 lot of a $1 instrument can lose at most $1 -- a $100 budget has no stop.
      expect(
        ManualRiskSlCalculator.compute(
          legs: const [ManualRiskLeg(volume: 0.01, openPrice: 1)],
          side: OrderSide.buy,
          balance: 10000,
          riskPercent: 1,
          tickValue: 1,
          tickSize: 0.01,
        ),
        isNull,
      );
    });
  });

  group('broker limit (over budget)', () {
    test('a budget stop behind the price is moved to the closest allowed level', () {
      final limited = ManualRiskSlCalculator.applyBrokerLimit(
        stopLoss: 2352.95,
        side: OrderSide.buy,
        bid: 2340.00,
        ask: 2340.20,
        point: 0.01,
        tickSize: 0.01,
        stopsLevelPoints: 50,
      );
      expect(limited.overBudget, isTrue);
      expect(limited.stopLoss, 2339.49);
    });

    test('a sell mirrors above the ask', () {
      final limited = ManualRiskSlCalculator.applyBrokerLimit(
        stopLoss: 2356.86,
        side: OrderSide.sell,
        bid: 2360.00,
        ask: 2360.20,
        point: 0.01,
        tickSize: 0.01,
      );
      expect(limited.overBudget, isTrue);
      expect(limited.stopLoss, 2360.21);
    });

    test('a stop clear of the price is left alone', () {
      final limited = ManualRiskSlCalculator.applyBrokerLimit(
        stopLoss: 2250,
        side: OrderSide.buy,
        bid: 2350,
        ask: 2350.2,
        point: 0.01,
        tickSize: 0.01,
        stopsLevelPoints: 50,
      );
      expect(limited.overBudget, isFalse);
      expect(limited.stopLoss, 2250);
    });
  });
}
