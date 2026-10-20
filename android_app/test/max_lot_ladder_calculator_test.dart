import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/models/deploy_max_lot_ladder.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/core/utils/max_lot_ladder_calculator.dart';

const eurusd = SymbolInfo(
  name: 'EURUSD',
  digits: 5,
  point: 0.00001,
  tickValue: 1.0,
  tickSize: 0.00001,
  volumeMin: 0.01,
  volumeMax: 100,
  volumeStep: 0.01,
  spreadPoints: 10,
  contractSize: 100000,
);

const xauusd = SymbolInfo(
  name: 'XAUUSD',
  digits: 2,
  point: 0.01,
  tickValue: 1.0,
  tickSize: 0.01,
  volumeMin: 0.01,
  volumeMax: 100,
  volumeStep: 0.01,
  spreadPoints: 30,
  contractSize: 100,
);

MaxLotLadderInput _in({
  SymbolInfo symbol = eurusd,
  OrderSide side = OrderSide.buy,
  double? sl,
  MaxLotRisk risk = MaxLotRisk.full,
  int leverage = 500,
  double balance = 200,
  double? freeMargin = 200,
  int maxOrders = 500,
  double stopOut = 50,
  double slDistance = 0,
}) {
  final isGold = symbol.name == 'XAUUSD';
  final bid = isGold ? 2400.20 : 1.08510;
  final ask = isGold ? 2400.50 : 1.08520;
  return MaxLotLadderInput(
    side: side,
    slPrice: sl ?? (isGold ? (side == OrderSide.buy ? 2395.00 : 2406.00) : (side == OrderSide.buy ? 1.08300 : 1.08740)),
    risk: risk,
    balance: balance,
    equity: balance,
    freeMargin: freeMargin,
    leverage: leverage,
    bid: bid,
    ask: ask,
    symbol: symbol,
    maxOrders: maxOrders,
    stopOutLevel: stopOut,
    lastOrderSlDistance: slDistance,
  );
}

MaxLotLadderPlan _plan(MaxLotLadderInput input) {
  final r = computeMaxLotLadder(input);
  expect(r.error, isNull, reason: 'expected a plan, got ${r.error}');
  return r.plan!;
}

void main() {
  group('computeMaxLotLadder', () {
    test('Half EURUSD at 1:1000 places every order the risk allows (83 x 0.01)', () {
      final p = _plan(_in(risk: MaxLotRisk.half, leverage: 1000));
      expect(p.orderCount, 83);
      expect(p.limitedBy, MaxLotLimit.risk);
      expect(p.lossAtSl, closeTo(99.60, 0.01));
      expect(p.lotPerLevel, 0.01);
    });

    test('first order is the market entry and the last sits a pip plus the spread short of the stop', () {
      final p = _plan(_in(risk: MaxLotRisk.half, leverage: 1000));
      expect(p.levels.first, 1.08520);
      // Stop 1.08300 + 1 pip + 1 pip spread: its bid at fill keeps a pip clear.
      expect(p.levels.last, 1.08320);
      for (var i = 1; i < p.levels.length; i++) {
        expect(p.levels[i], lessThan(p.levels[i - 1]), reason: 'BUY levels must step down toward the stop');
      }
    });

    test('never risks more than the chosen share of balance', () {
      for (final symbol in [eurusd, xauusd]) {
        for (final risk in MaxLotRisk.values) {
          for (final lev in [100, 500, 1000]) {
            for (final side in OrderSide.values) {
              final r = computeMaxLotLadder(_in(symbol: symbol, risk: risk, leverage: lev, side: side));
              if (r.plan == null) continue;
              expect(
                r.plan!.lossAtSl,
                lessThanOrEqualTo(200 * risk.percent / 100 + 1e-9),
                reason: '${symbol.name} $risk 1:$lev $side',
              );
            }
          }
        }
      }
    });

    test('Full is cut so the broker stop-out cannot fire before the stop', () {
      final p = _plan(_in(leverage: 1000));
      // With everything filled at the stop, equity must stay above 50% of margin.
      expect(200 - p.lossAtSl, greaterThan(0.5 * p.marginAllFilled));
      expect(p.limitedBy, anyOf(MaxLotLimit.stopOut, MaxLotLimit.margin));
      expect(p.effectiveRiskPercent, lessThan(100));
    });

    test('low leverage cuts the count to what margin can carry', () {
      final p = _plan(_in(leverage: 100));
      expect(p.limitedBy, anyOf(MaxLotLimit.margin, MaxLotLimit.stopOut));
      final high = _plan(_in(leverage: 1000));
      expect(p.orderCount, lessThan(high.orderCount));
    });

    test('respects the order cap and raises the lot to use the risk left over', () {
      final p = _plan(_in(risk: MaxLotRisk.half, leverage: 1000, maxOrders: 40));
      expect(p.orderCount, 40);
      expect(p.lotRaised, isTrue);
      expect(p.lotPerLevel, 0.02);
      expect(p.limitedBy, MaxLotLimit.risk);
      expect(p.lossAtSl, lessThanOrEqualTo(100));
    });

    test('keeps the order cap at the minimum lot when one step up would break a limit', () {
      final p = _plan(_in(risk: MaxLotRisk.half, leverage: 1000, maxOrders: 80));
      expect(p.orderCount, 80);
      expect(p.lotPerLevel, 0.01);
      expect(p.lotRaised, isFalse);
      expect(p.limitedBy, MaxLotLimit.orderCap);
    });

    test('large account with a capped count sizes up the lot (gold, 100k, 200 orders)', () {
      final p = _plan(
        _in(symbol: xauusd, sl: 2378.00, balance: 100000, freeMargin: 100000, leverage: 100, maxOrders: 200),
      );
      expect(p.orderCount, 200);
      expect(p.lotRaised, isTrue);
      expect(p.lotPerLevel, greaterThan(0.01));
      expect((p.lotPerLevel * 100).round() / 100, p.lotPerLevel, reason: 'a whole volume step');
      expect(p.lossAtSl, lessThanOrEqualTo(100000));
      expect(p.limitedBy, isIn([MaxLotLimit.risk, MaxLotLimit.margin, MaxLotLimit.stopOut]));
    });

    test('stops at the 1-lot per-order ceiling', () {
      final p = _plan(_in(balance: 10000000, freeMargin: 10000000, maxOrders: 1));
      expect(p.orderCount, 1);
      expect(p.lotPerLevel, maxLotPerOrder);
      expect(p.limitedBy, MaxLotLimit.lotCap);
    });

    test('respects the broker volume max below 1 lot', () {
      const capped = SymbolInfo(
        name: 'EURUSD',
        digits: 5,
        point: 0.00001,
        tickValue: 1.0,
        tickSize: 0.00001,
        volumeMin: 0.01,
        volumeMax: 0.5,
        volumeStep: 0.01,
        spreadPoints: 10,
        contractSize: 100000,
      );
      final p = _plan(_in(symbol: capped, balance: 10000000, freeMargin: 10000000, maxOrders: 1));
      expect(p.lotPerLevel, 0.5);
      expect(p.limitedBy, MaxLotLimit.lotCap);
    });

    test('a risk-limited ladder stays at the minimum lot', () {
      final p = _plan(_in(risk: MaxLotRisk.half, leverage: 1000));
      expect(p.lotPerLevel, 0.01);
      expect(p.lotRaised, isFalse);
    });

    test('is limited by range when orders would be closer than one tick', () {
      // Stop 1.2 pips under the bid: 2 ticks of room after the 1-pip gap.
      final r = computeMaxLotLadder(_in(sl: 1.08498, risk: MaxLotRisk.half, leverage: 1000));
      expect(r.plan!.orderCount, lessThanOrEqualTo(13));
      expect(r.plan!.levels.toSet().length, r.plan!.orderCount, reason: 'no two orders at the same price');
    });

    test('Sell ladders step up toward a stop above the market', () {
      final p = _plan(_in(side: OrderSide.sell, risk: MaxLotRisk.half, leverage: 1000));
      expect(p.levels.first, 1.08510);
      expect(p.levels.last, 1.08720);
      expect(p.levels[1], greaterThan(p.levels[0]));
    });

    test('rejects a stop on the wrong side of the market', () {
      expect(computeMaxLotLadder(_in(sl: 1.0900)).error, MaxLotLadderError.slWrongSide);
      expect(computeMaxLotLadder(_in(side: OrderSide.sell, sl: 1.0800)).error, MaxLotLadderError.slWrongSide);
    });

    test('rejects a stop too close for the broker stops level to fit one order', () {
      const wide = SymbolInfo(
        name: 'EURUSD',
        digits: 5,
        point: 0.00001,
        tickValue: 1.0,
        tickSize: 0.00001,
        volumeMin: 0.01,
        volumeMax: 100,
        volumeStep: 0.01,
        spreadPoints: 10,
        contractSize: 100000,
        stopsLevelPoints: 30,
      );
      // 1 pip under the bid, but the broker wants 3 pips between order and stop.
      expect(computeMaxLotLadder(_in(symbol: wide, sl: 1.08500)).error, MaxLotLadderError.slTooClose);
    });

    test('reports tooSmall when not even one minimum order fits', () {
      expect(computeMaxLotLadder(_in(balance: 1, freeMargin: 1)).error, MaxLotLadderError.tooSmall);
    });

    test('reports missing data instead of guessing', () {
      expect(computeMaxLotLadder(_in(leverage: 0)).error, MaxLotLadderError.missingData);
      expect(computeMaxLotLadder(_in(maxOrders: 0)).error, MaxLotLadderError.missingData);
    });

    test('keeps the last order outside the broker stops level', () {
      const wide = SymbolInfo(
        name: 'EURUSD',
        digits: 5,
        point: 0.00001,
        tickValue: 1.0,
        tickSize: 0.00001,
        volumeMin: 0.01,
        volumeMax: 100,
        volumeStep: 0.01,
        spreadPoints: 10,
        contractSize: 100000,
        stopsLevelPoints: 30,
      );
      final p = _plan(_in(symbol: wide, risk: MaxLotRisk.half, leverage: 1000));
      // 30-point stops level + 10-point spread above the 1.08300 stop.
      expect(p.levels.last, 1.08340);
    });

    test('last order to SL distance moves the last BUY order away from the stop', () {
      final base = _plan(_in(risk: MaxLotRisk.half, leverage: 1000));
      final p = _plan(_in(risk: MaxLotRisk.half, leverage: 1000, slDistance: 0.0010));
      // Stop 1.08300 + 10 pips + 1 pip spread.
      expect(p.levels.last, 1.08410);
      expect(p.levels.first, 1.08520);
      expect(p.orderCount, lessThan(base.orderCount), reason: 'a shorter range holds fewer orders');
      expect(p.effectiveRiskPercent, lessThanOrEqualTo(50.0 + 1e-9));
    });

    test('last order to SL distance moves the last SELL order away from the stop', () {
      final p = _plan(_in(side: OrderSide.sell, risk: MaxLotRisk.half, leverage: 1000, slDistance: 0.0010));
      // Stop 1.08740 - 10 pips - 1 pip spread.
      expect(p.levels.last, 1.08630);
      expect(p.levels.first, 1.08510);
    });

    test('gold: a distance of 5 keeps the last BUY order \$5 plus the spread above the stop', () {
      final p = _plan(_in(symbol: xauusd, risk: MaxLotRisk.half, leverage: 1000, slDistance: 5));
      // Stop 2395.00 + 5.00 + 0.30 spread.
      expect(p.levels.last, 2400.30);
    });

    test('a distance under the broker minimum changes nothing', () {
      final base = _plan(_in(risk: MaxLotRisk.half, leverage: 1000));
      final p = _plan(_in(risk: MaxLotRisk.half, leverage: 1000, slDistance: 0.00005));
      expect(p.levels, base.levels);
    });

    test('a distance wider than the room to the stop is slTooClose', () {
      expect(computeMaxLotLadder(_in(slDistance: 0.0030)).error, MaxLotLadderError.slTooClose);
    });

    test('a negative distance is ignored', () {
      final base = _plan(_in(risk: MaxLotRisk.half, leverage: 1000));
      final p = _plan(_in(risk: MaxLotRisk.half, leverage: 1000, slDistance: -0.0005));
      expect(p.levels, base.levels);
    });

    test('gold Half at 1:1000 is set by risk and spends nearly all of the half', () {
      // Gold's "pip" is one 0.01 tick; with the 30-cent spread on top the last
      // order sits 31 cents above the stop, so its bid at fill is still a cent
      // clear (the 1-cent gap it used to have was refused as "bad stops").
      final p = _plan(_in(symbol: xauusd, risk: MaxLotRisk.half, leverage: 1000));
      expect(p.limitedBy, MaxLotLimit.risk);
      expect(p.levels.last, 2395.31);
      expect(p.lossAtSl, inInclusiveRange(95, 100));
    });
  });
}
