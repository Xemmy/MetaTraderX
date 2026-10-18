import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/rank_legs.dart';
import 'package:flutter_test/flutter_test.dart';

BasketPosition leg(int ticket, double? openPrice, double volume, {OrderSide? side = OrderSide.buy, double pnl = 0}) =>
    BasketPosition(
      ticket: ticket,
      orderId: 'o$ticket',
      tranche: 'Grid-L1',
      symbol: 'XAUUSD',
      floatingPnl: pnl,
      swap: 0,
      commission: 0,
      direction: side,
      volume: volume,
      openPrice: openPrice,
    );

void main() {
  // The trader's own example: buys 1.00 @ 4444, 0.50 @ 4440, 0.50 @ 4439.
  final xau = [leg(3, 4439, 0.5), leg(1, 4444, 1.0), leg(2, 4440, 0.5)];
  List<int> tickets(List<BasketPosition> legs) => [for (final p in legs) p.ticket];

  group('pickByRank', () {
    test('Top 1 is the highest entry, whatever its size', () {
      expect(tickets(pickByRank(xau, side: OrderSide.buy, end: RankEnd.top, count: 1)), [1]);
    });

    test('Top 2 adds the next-highest entry', () {
      expect(tickets(pickByRank(xau, side: OrderSide.buy, end: RankEnd.top, count: 2)), [1, 2]);
    });

    test('Bottom 1 is the lowest entry', () {
      expect(tickets(pickByRank(xau, side: OrderSide.buy, end: RankEnd.bottom, count: 1)), [3]);
    });

    test('ranks by price, not by dollar P/L', () {
      final legs = [leg(1, 4444, 1.0, pnl: -50), leg(2, 4440, 0.5, pnl: 10)];
      expect(tickets(pickByRank(legs, side: OrderSide.buy, end: RankEnd.top, count: 1)), [1]);
    });

    test('equal prices tie-break on the older (lower) ticket, deterministically', () {
      final legs = [leg(9, 4440, 0.5), leg(4, 4440, 0.5), leg(7, 4440, 0.5)];
      expect(tickets(pickByRank(legs, side: OrderSide.buy, end: RankEnd.top, count: 2)), [4, 7]);
      expect(tickets(pickByRank(legs, side: OrderSide.buy, end: RankEnd.bottom, count: 2)), [4, 7]);
    });

    test('only the requested side is ranked', () {
      final mixed = [...xau, leg(8, 4450, 1.0, side: OrderSide.sell)];
      expect(tickets(pickByRank(mixed, side: OrderSide.buy, end: RankEnd.top, count: 1)), [1]);
      expect(tickets(pickByRank(mixed, side: OrderSide.sell, end: RankEnd.top, count: 5)), [8]);
    });

    test('count is clamped to the ladder, and 0 picks nothing', () {
      expect(pickByRank(xau, side: OrderSide.buy, end: RankEnd.top, count: 10), hasLength(3));
      expect(pickByRank(xau, side: OrderSide.buy, end: RankEnd.top, count: 0), isEmpty);
    });
  });

  group('unrankableCount', () {
    test('counts legs missing an entry price or side (older EA builds)', () {
      final legs = [...xau, leg(5, null, 0.1), leg(6, 4441, 0.1, side: null)];
      expect(unrankableCount(legs), 2);
      expect(unrankableCount(xau), 0);
    });
  });

  test('netPnlOf includes swap and commission', () {
    final p = BasketPosition(
      ticket: 1,
      orderId: 'o',
      tranche: 'Grid-L1',
      symbol: 'XAUUSD',
      floatingPnl: 10,
      swap: -1.5,
      commission: -2,
      direction: OrderSide.buy,
      volume: 1,
      openPrice: 4444,
    );
    expect(netPnlOf([p]), closeTo(6.5, 1e-9));
  });

  group('totalLotsOf', () {
    test('sums every leg\'s volume', () {
      expect(totalLotsOf(xau), closeTo(2.0, 1e-9));
    });

    test('is 0 for no legs', () {
      expect(totalLotsOf(const []), 0);
    });
  });
}
