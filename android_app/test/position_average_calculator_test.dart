import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/position_average_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

BasketPosition leg({
  required String symbol,
  required String direction,
  double? volume,
  double? openPrice,
  double floatingPnl = 0,
  double swap = 0,
  double commission = 0,
  double? currentPrice,
  double? sl,
  double? tp,
  int ticket = 1,
  bool isManaged = true,
}) {
  return BasketPosition.fromJson({
    'ticket': ticket,
    'orderId': 'o-$ticket',
    'tranche': 'Manual',
    'symbol': symbol,
    'direction': direction,
    'floatingPnl': floatingPnl,
    'swap': swap,
    'commission': commission,
    'isManaged': isManaged,
    if (volume != null) 'volume': volume,
    if (openPrice != null) 'openPrice': openPrice,
    if (currentPrice != null) 'currentPrice': currentPrice,
    if (sl != null) 'sl': sl,
    if (tp != null) 'tp': tp,
  });
}

void main() {
  group('weightedAverageEntry', () {
    test('weights each entry by its lot size, not by leg count', () {
      // The worked example this was asked for: bought at 20 with 1 lot and at
      // 10 with 2 lots. A plain mean would say 15 and be wrong -- the 10 is
      // carrying twice the size, so the true average sits nearer to it.
      final average = weightedAverageEntry([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 10.0, ticket: 2),
      ]);
      expect(average, closeTo(13.3333333, 1e-6));
    });

    test('a single leg averages to its own entry', () {
      final average = weightedAverageEntry([
        leg(symbol: 'EURUSD', direction: 'BUY', volume: 0.5, openPrice: 1.0850),
      ]);
      expect(average, closeTo(1.0850, 1e-9));
    });

    test('equal lots reduce to the plain mean', () {
      final average = weightedAverageEntry([
        leg(symbol: 'EURUSD', direction: 'BUY', volume: 1.0, openPrice: 1.10, ticket: 1),
        leg(symbol: 'EURUSD', direction: 'BUY', volume: 1.0, openPrice: 1.20, ticket: 2),
      ]);
      expect(average, closeTo(1.15, 1e-9));
    });

    test('returns null rather than 0 when nothing usable is reported', () {
      // 0 would render as a real price and be believed. An older EA build
      // that reports neither volume nor openPrice must produce no figure at
      // all, not a confident wrong one.
      expect(weightedAverageEntry([]), isNull);
      expect(
        weightedAverageEntry([leg(symbol: 'EURUSD', direction: 'BUY')]),
        isNull,
      );
    });

    test('skips zero-volume legs instead of dividing by zero', () {
      final average = weightedAverageEntry([
        leg(symbol: 'EURUSD', direction: 'BUY', volume: 0, openPrice: 1.0, ticket: 1),
        leg(symbol: 'EURUSD', direction: 'BUY', volume: 2.0, openPrice: 1.5, ticket: 2),
      ]);
      expect(average, closeTo(1.5, 1e-9));
    });
  });

  group('averagesBySymbolAndSide', () {
    test('keeps buys and sells apart and reports both', () {
      // The "2 buys and 1 sell" case. Blending them would give one number
      // describing no position anyone holds -- the legs profit in opposite
      // directions.
      final averages = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 10.0, ticket: 2),
        leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 3),
      ]);

      expect(averages, hasLength(2));

      final buys = averages.firstWhere((a) => a.direction == OrderSide.buy);
      expect(buys.weightedAverageEntry, closeTo(13.3333333, 1e-6));
      expect(buys.totalVolume, closeTo(3.0, 1e-9));
      expect(buys.legCount, 2);

      final sells = averages.firstWhere((a) => a.direction == OrderSide.sell);
      expect(sells.weightedAverageEntry, closeTo(30.0, 1e-9));
      expect(sells.totalVolume, closeTo(1.0, 1e-9));
      expect(sells.legCount, 1);
    });

    test('separates symbols as well as sides', () {
      final averages = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, ticket: 1),
        leg(symbol: 'EURUSD', direction: 'BUY', volume: 1.0, openPrice: 1.10, ticket: 2),
      ]);
      expect(averages, hasLength(2));
      // Sorted by symbol, so ordering is stable across rebuilds rather than
      // following whatever order the EA walked its list in.
      expect(averages.first.symbol, 'EURUSD');
      expect(averages.last.symbol, 'XAUUSD');
    });

    test('buys sort before sells on the same symbol', () {
      final averages = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 2),
      ]);
      expect(averages.first.direction, OrderSide.buy);
      expect(averages.last.direction, OrderSide.sell);
    });

    test('drops legs with no reported side rather than guessing one', () {
      final averages = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', volume: 1.0, openPrice: 20.0, direction: 'NONSENSE', ticket: 1),
      ]);
      expect(averages, isEmpty);
    });
  });

  group('distanceToBreakeven', () {
    test('a BUY needs price to RISE to its average', () {
      final side = averagesBySymbolAndSide([
        leg(
          symbol: 'XAUUSD',
          direction: 'BUY',
          volume: 1.0,
          openPrice: 2000.0,
          currentPrice: 1990.0,
        ),
      ]).single;
      // 10 to go, and positive means "not there yet".
      expect(side.distanceToBreakeven, closeTo(10.0, 1e-9));
    });

    test('a SELL needs price to FALL to its average -- the sign flips', () {
      // Reported as a bare difference this would read backwards on one of the
      // two sides, which is the sort of thing someone acts on before noticing.
      final side = averagesBySymbolAndSide([
        leg(
          symbol: 'XAUUSD',
          direction: 'SELL',
          volume: 1.0,
          openPrice: 2000.0,
          currentPrice: 2010.0,
        ),
      ]).single;
      expect(side.distanceToBreakeven, closeTo(10.0, 1e-9));
    });

    test('goes negative once price is already past the average', () {
      final side = averagesBySymbolAndSide([
        leg(
          symbol: 'XAUUSD',
          direction: 'BUY',
          volume: 1.0,
          openPrice: 2000.0,
          currentPrice: 2015.0,
        ),
      ]).single;
      expect(side.distanceToBreakeven, closeTo(-15.0, 1e-9));
    });

    test('is null rather than 0 when the EA reports no current price', () {
      final side = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0),
      ]).single;
      expect(side.distanceToBreakeven, isNull);
    });
  });

  group('costs vs the raw average', () {
    test('netPnl adds swap and commission to the gross figure', () {
      // floatingPnl is MT5's POSITION_PROFIT, which EXCLUDES both -- which is
      // precisely why the weighted average entry is not the price that gets
      // you out flat, and why the panel shows the cost line beside it.
      final side = averagesBySymbolAndSide([
        leg(
          symbol: 'XAUUSD',
          direction: 'BUY',
          volume: 1.0,
          openPrice: 2000.0,
          floatingPnl: 10.0,
          swap: -2.5,
          commission: -3.0,
        ),
      ]).single;
      expect(side.grossPnl, closeTo(10.0, 1e-9));
      expect(side.costs, closeTo(-5.5, 1e-9));
      expect(side.netPnl, closeTo(4.5, 1e-9));
      expect(side.isNetPositive, isTrue);
    });

    test('a side can be gross-positive and net-negative', () {
      // The exact case the cost line exists to catch: price says you are up,
      // the account says you are not.
      final side = averagesBySymbolAndSide([
        leg(
          symbol: 'XAUUSD',
          direction: 'BUY',
          volume: 1.0,
          openPrice: 2000.0,
          floatingPnl: 4.0,
          swap: -6.0,
          commission: -1.0,
        ),
      ]).single;
      expect(side.grossPnl, greaterThan(0));
      expect(side.netPnl, closeTo(-3.0, 1e-9));
      expect(side.isNetPositive, isFalse);
    });

    test('sums gross, costs and volume across every leg on the side', () {
      final side = averagesBySymbolAndSide([
        leg(
          symbol: 'XAUUSD',
          direction: 'BUY',
          volume: 1.0,
          openPrice: 20.0,
          floatingPnl: -7.0,
          swap: -1.0,
          commission: -2.0,
          ticket: 1,
        ),
        leg(
          symbol: 'XAUUSD',
          direction: 'BUY',
          volume: 2.0,
          openPrice: 10.0,
          floatingPnl: -3.0,
          swap: -0.5,
          commission: -4.0,
          ticket: 2,
        ),
      ]).single;
      expect(side.totalVolume, closeTo(3.0, 1e-9));
      expect(side.grossPnl, closeTo(-10.0, 1e-9));
      expect(side.costs, closeTo(-7.5, 1e-9));
      expect(side.netPnl, closeTo(-17.5, 1e-9));
    });
  });

  group('stop summaries (SL/TP)', () {
    test('reports no legs set when nothing has a stop', () {
      final side = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, ticket: 1),
      ]).single;
      expect(side.sl.noneSet, isTrue);
      expect(side.tp.noneSet, isTrue);
      expect(side.sl.uniformValue, isNull);
    });

    test('a single leg with a stop reports it as uniform and complete', () {
      final side = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, sl: 1990.0, tp: 2020.0, ticket: 1),
      ]).single;
      expect(side.sl.legsSet, 1);
      expect(side.sl.legCount, 1);
      expect(side.sl.allSet, isTrue);
      expect(side.sl.uniformValue, closeTo(1990.0, 1e-9));
      expect(side.tp.uniformValue, closeTo(2020.0, 1e-9));
    });

    test('two legs sharing the same stop report a uniform value', () {
      final side = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, sl: 1990.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2010.0, sl: 1990.0, ticket: 2),
      ]).single;
      expect(side.sl.legsSet, 2);
      expect(side.sl.allSet, isTrue);
      expect(side.sl.uniformValue, closeTo(1990.0, 1e-9));
    });

    test('legs with different stops report no uniform value', () {
      final side = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, sl: 1990.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2010.0, sl: 1985.0, ticket: 2),
      ]).single;
      expect(side.sl.legsSet, 2);
      expect(side.sl.allSet, isTrue);
      expect(side.sl.uniformValue, isNull, reason: 'disagreeing prices must not collapse to one');
    });

    test('a stop set on only some legs is neither noneSet nor allSet', () {
      final side = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, tp: 2020.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2010.0, ticket: 2),
      ]).single;
      expect(side.tp.legsSet, 1);
      expect(side.tp.legCount, 2);
      expect(side.tp.noneSet, isFalse);
      expect(side.tp.allSet, isFalse);
      expect(side.tp.uniformValue, closeTo(2020.0, 1e-9), reason: 'the one leg that has it still agrees with itself');
    });
  });

  group('riskToSlUsd / profitToTpUsd', () {
    test('null for both when no tickInfoForSymbol is supplied', () {
      // The default: callers with no live tick meta yet get exactly the
      // prior behaviour rather than a fabricated $0.
      final side = averagesBySymbolAndSide([
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, sl: 1990.0, tp: 2020.0),
      ]).single;
      expect(side.riskToSlUsd, isNull);
      expect(side.profitToTpUsd, isNull);
    });

    test('null when the symbol has no tick info yet, even with a lookup supplied', () {
      final side = averagesBySymbolAndSide(
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, sl: 1990.0)],
        tickInfoForSymbol: (_) => null,
      ).single;
      expect(side.riskToSlUsd, isNull);
    });

    test('one leg: (|entry - stop| / tickSize) * tickValue * volume', () {
      // 10 price units of risk, tickSize 0.01, tickValue 1 -> 1000 ticks * $1
      // * 1.0 lot = $1000.
      final side = averagesBySymbolAndSide(
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, sl: 1990.0, tp: 2020.0)],
        tickInfoForSymbol: (_) => (tickValue: 1.0, tickSize: 0.01),
      ).single;
      expect(side.riskToSlUsd, closeTo(1000.0, 1e-6));
      expect(side.profitToTpUsd, closeTo(2000.0, 1e-6));
    });

    test('sums each leg off its OWN entry and stop, not the weighted average', () {
      // Two legs with different entries and different stops -- summing at
      // the side's average price/uniform stop would give the wrong figure;
      // this must match summing the two legs independently.
      final side = averagesBySymbolAndSide(
        [
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, sl: 1990.0, ticket: 1),
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 2010.0, sl: 1985.0, ticket: 2),
        ],
        tickInfoForSymbol: (_) => (tickValue: 1.0, tickSize: 0.01),
      ).single;
      // Leg 1: |2000-1990|/0.01 * 1 * 1.0 = 1000
      // Leg 2: |2010-1985|/0.01 * 1 * 2.0 = 5000
      expect(side.riskToSlUsd, closeTo(6000.0, 1e-6));
    });

    test('only sums legs that actually carry that stop', () {
      final side = averagesBySymbolAndSide(
        [
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, tp: 2020.0, ticket: 1),
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2010.0, ticket: 2),
        ],
        tickInfoForSymbol: (_) => (tickValue: 1.0, tickSize: 0.01),
      ).single;
      expect(side.riskToSlUsd, isNull, reason: 'no leg on this side has an SL at all');
      expect(side.profitToTpUsd, closeTo(2000.0, 1e-6));
    });
  });

  group('positionsWithBothManagedAndHandOpened', () {
    test('no overlap returns nothing', () {
      final result = positionsWithBothManagedAndHandOpened(
        [leg(symbol: 'EURUSD', direction: 'BUY', volume: 1.0, openPrice: 1.10, isManaged: true, ticket: 1)],
        [leg(symbol: 'GBPUSD', direction: 'BUY', volume: 1.0, openPrice: 1.25, isManaged: false, ticket: 2)],
      );
      expect(result, isEmpty);
    });

    test('returns only the legs on a symbol/side present in both, dropping the rest', () {
      final managed = [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, isManaged: true, ticket: 1),
        // Same symbol, opposite side -- not part of the overlap.
        leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 2100.0, isManaged: true, ticket: 2),
      ];
      final unmanaged = [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 0.5, openPrice: 2010.0, isManaged: false, ticket: 3),
      ];

      final result = positionsWithBothManagedAndHandOpened(managed, unmanaged);
      expect(result, hasLength(2));
      expect(result.map((p) => p.ticket), containsAll([1, 3]));
      expect(result.map((p) => p.ticket), isNot(contains(2)));
    });

    test('same symbol but opposite directions is not overlap', () {
      final result = positionsWithBothManagedAndHandOpened(
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, isManaged: true, ticket: 1)],
        [leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 2000.0, isManaged: false, ticket: 2)],
      );
      expect(result, isEmpty);
    });
  });

  test('counts legs the EA under-reported so the UI can say the average is partial', () {
    // An older EA build sends no volume/openPrice. Those legs still carry
    // real P&L, so they are counted in the money but cannot enter the price
    // average -- and presenting a partial average as the whole is how someone
    // ends up trusting the wrong number.
    final side = averagesBySymbolAndSide([
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, floatingPnl: -5, ticket: 1),
      leg(symbol: 'XAUUSD', direction: 'BUY', floatingPnl: -9, ticket: 2),
    ]).single;
    expect(side.excludedLegs, 1);
    expect(side.legCount, 2);
    expect(side.totalVolume, closeTo(1.0, 1e-9));
    expect(side.weightedAverageEntry, closeTo(20.0, 1e-9));
    expect(side.grossPnl, closeTo(-14.0, 1e-9), reason: 'money still counts every leg');
  });
  group('pending (resting) orders', () {
    PendingOrder resting({
      String symbol = 'XAUUSD',
      OrderSide? direction = OrderSide.buy,
      double volume = 1.0,
      double price = 1980.0,
      double? sl = 1970.0,
      double? tp,
      int ticket = 100,
    }) =>
        PendingOrder(
          ticket: ticket,
          orderId: 'g',
          tranche: 'Grid-L2',
          symbol: symbol,
          volume: volume,
          price: price,
          direction: direction,
          sl: sl,
          tp: tp,
        );

    final open = [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, sl: 1970.0)];
    ({double tickValue, double tickSize})? tick(String _) => (tickValue: 1.0, tickSize: 0.01);

    test('adds each resting order\'s own SL risk to the side total', () {
      final side = averagesBySymbolAndSide(
        open,
        tickInfoForSymbol: tick,
        pendingOrders: [resting(), resting(price: 1960.0, volume: 2.0, sl: 1950.0, ticket: 101)],
      ).single;
      // open: 30/0.01*1 = 3000; pending: 10/0.01*1 = 1000 and 10/0.01*2 = 2000
      expect(side.riskToSlUsd, closeTo(3000.0, 1e-6));
      expect(side.pendingCount, 2);
      expect(side.pendingRiskToSlUsd, closeTo(3000.0, 1e-6));
      expect(side.totalRiskToSlUsd, closeTo(6000.0, 1e-6));
    });

    test('ignores other symbols and the opposite side', () {
      final side = averagesBySymbolAndSide(
        open,
        tickInfoForSymbol: tick,
        pendingOrders: [resting(symbol: 'EURUSD'), resting(direction: OrderSide.sell), resting(direction: null)],
      ).single;
      expect(side.pendingCount, 0);
      expect(side.pendingRiskToSlUsd, isNull);
      expect(side.totalRiskToSlUsd, closeTo(3000.0, 1e-6));
    });

    test('pending without tick info or without SL stays null, never zero', () {
      final noTick = averagesBySymbolAndSide(open, pendingOrders: [resting()]).single;
      expect(noTick.pendingRiskToSlUsd, isNull);
      final noSl = averagesBySymbolAndSide(open, tickInfoForSymbol: tick, pendingOrders: [resting(sl: null)]).single;
      expect(noSl.pendingRiskToSlUsd, isNull);
    });

    test('pending TP profit is summed separately', () {
      final side = averagesBySymbolAndSide(
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 2000.0, tp: 2010.0)],
        tickInfoForSymbol: tick,
        pendingOrders: [resting(sl: null, tp: 1990.0)],
      ).single;
      expect(side.pendingProfitToTpUsd, closeTo(1000.0, 1e-6));
      expect(side.totalProfitToTpUsd, closeTo(2000.0, 1e-6));
    });

    test('without a pending list the figures are unchanged', () {
      final side = averagesBySymbolAndSide(open, tickInfoForSymbol: tick).single;
      expect(side.pendingCount, 0);
      expect(side.totalRiskToSlUsd, side.riskToSlUsd);
    });
  });
}
