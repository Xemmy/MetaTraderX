import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/features/positions/widgets/exposure_strip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

BasketPosition _pos({
  required int ticket,
  required OrderSide side,
  required double volume,
  String symbol = 'XAUUSD',
  double pnl = 0,
  bool managed = true,
}) => BasketPosition(
  ticket: ticket,
  orderId: managed ? 'grid-1' : '',
  tranche: 'Grid-L0',
  symbol: symbol,
  floatingPnl: pnl,
  swap: 0,
  commission: 0,
  direction: side,
  volume: volume,
  isManaged: managed,
  magic: managed ? null : 0,
);

void main() {
  group('computeExposure', () {
    test('sums buy and sell lots per symbol and nets them', () {
      final positions = [
        for (var i = 0; i < 54; i++)
          _pos(ticket: i, side: OrderSide.buy, volume: 0.05, managed: false, pnl: -50),
        for (var i = 0; i < 58; i++)
          _pos(ticket: 100 + i, side: OrderSide.sell, volume: 0.05, pnl: -20),
      ];
      final e = computeExposure(positions).single;
      expect(e.buyCount, 54);
      expect(e.sellCount, 58);
      expect(e.buyLots, closeTo(2.70, 1e-9));
      expect(e.sellLots, closeTo(2.90, 1e-9));
      expect(e.netLots, closeTo(-0.20, 1e-9));
      expect(e.isFlat, isFalse);
      expect(e.netPnl, closeTo(-54 * 50 - 58 * 20, 1e-6));
    });

    test('equal sides read as flat despite float noise', () {
      final positions = [
        for (var i = 0; i < 10; i++) _pos(ticket: i, side: OrderSide.buy, volume: 0.01),
        _pos(ticket: 99, side: OrderSide.sell, volume: 0.10),
      ];
      expect(computeExposure(positions).single.isFlat, isTrue);
    });

    test('counts hedged tickets and ignores a position with no volume in lots', () {
      final positions = [
        _pos(ticket: 1, side: OrderSide.buy, volume: 1),
        const BasketPosition(
          ticket: 2,
          orderId: '',
          tranche: 'A-Scalp',
          symbol: 'XAUUSD',
          floatingPnl: 5,
          swap: 0,
          commission: 0,
        ),
      ];
      final e = computeExposure(positions, isHedged: (t) => t == 1).single;
      expect(e.hedgedCount, 1);
      expect(e.buyLots, 1);
      expect(e.netPnl, 5);
    });
  });

  group('ExposureStrip', () {
    Future<void> pump(WidgetTester tester, List<BasketPosition> positions,
        {bool Function(int)? isHedged}) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ExposureStrip(
            positions: positions,
            currency: 'USD',
            isHedged: isHedged,
          ),
        ),
      ));
    }

    testWidgets('shows buy, sell and net lots with the hedge mark', (tester) async {
      await pump(
        tester,
        [
          _pos(ticket: 1, side: OrderSide.buy, volume: 2.70, managed: false),
          _pos(ticket: 2, side: OrderSide.sell, volume: 2.90),
        ],
        isHedged: (t) => t == 1,
      );
      expect(find.text('2.70'), findsOneWidget);
      expect(find.text('2.90'), findsOneWidget);
      expect(find.text('0.20 SELL'), findsOneWidget);
      expect(find.text('hedged 1'), findsOneWidget);
      expect(find.text('Total'), findsNothing);
    });

    testWidgets('adds a Total row only for more than one symbol', (tester) async {
      await pump(tester, [
        _pos(ticket: 1, side: OrderSide.buy, volume: 1),
        _pos(ticket: 2, side: OrderSide.buy, volume: 1, symbol: 'EURUSD'),
      ]);
      expect(find.text('Total'), findsOneWidget);
      expect(find.text('hedged 1'), findsNothing);
    });

    testWidgets('a huge P/L fits a phone-width row', (tester) async {
      await pump(tester, [
        _pos(ticket: 1, side: OrderSide.buy, volume: 125.5, pnl: -12345678.9),
      ]);
      expect(tester.takeException(), isNull);
      expect(find.text(r'-$12,345,678.90'), findsOneWidget);
    });
  });
}
