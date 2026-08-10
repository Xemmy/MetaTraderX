import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/features/positions/widgets/pair_averages_section.dart';
import 'package:flutter/material.dart';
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
  int ticket = 1,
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
    if (volume != null) 'volume': volume,
    if (openPrice != null) 'openPrice': openPrice,
    if (currentPrice != null) 'currentPrice': currentPrice,
  });
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    List<BasketPosition> positions, {
    void Function(String, OrderSide)? onModifySide,
    void Function(String, bool)? onSetSymbolBreakevenClose,
    SymbolBreakevenCloseStatus? Function(String)? symbolBreakevenCloseStatus,
  }) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PairAveragesSection(
            positions: positions,
            title: 'Average entry per pair',
            onModifySide: onModifySide,
            onSetSymbolBreakevenClose: onSetSymbolBreakevenClose,
            symbolBreakevenCloseStatus: symbolBreakevenCloseStatus,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the lot-weighted average, not the plain mean', (tester) async {
    await pump(tester, [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 10.0, ticket: 2),
    ]);

    expect(find.textContaining('13.333'), findsOneWidget);
    expect(find.textContaining('15.000'), findsNothing, reason: 'the plain mean would be wrong');
    expect(find.textContaining('3.00 lots'), findsOneWidget);
    expect(find.textContaining('over 2 fills'), findsOneWidget);
  });

  testWidgets('renders BUY and SELL as separate blocks, both at once', (tester) async {
    // The "2 buys and 1 sell" case: one blended number across both sides
    // would describe no position anyone holds.
    await pump(tester, [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 2.0, openPrice: 10.0, ticket: 2),
      leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 3),
    ]);

    expect(find.text('BUY'), findsOneWidget);
    expect(find.text('SELL'), findsOneWidget);
    expect(find.textContaining('13.333'), findsOneWidget);
    expect(find.textContaining('30.000'), findsOneWidget);
  });

  testWidgets('says which way price has to move, per side', (tester) async {
    await pump(tester, [
      leg(
        symbol: 'XAUUSD',
        direction: 'BUY',
        volume: 1.0,
        openPrice: 2000.0,
        currentPrice: 1990.0,
        ticket: 1,
      ),
      leg(
        symbol: 'EURUSD',
        direction: 'SELL',
        volume: 1.0,
        openPrice: 1.1000,
        currentPrice: 1.1050,
        ticket: 2,
      ),
    ]);

    expect(find.textContaining('price must rise'), findsOneWidget);
    expect(find.textContaining('price must fall'), findsOneWidget);
  });

  testWidgets('reports being past the average rather than showing a negative distance', (tester) async {
    await pump(tester, [
      leg(
        symbol: 'XAUUSD',
        direction: 'BUY',
        volume: 1.0,
        openPrice: 2000.0,
        currentPrice: 2015.0,
      ),
    ]);
    expect(find.textContaining('Past it by'), findsOneWidget);
  });

  testWidgets('splits price P/L from costs so a gross win that is a net loss shows as one', (tester) async {
    // floatingPnl is POSITION_PROFIT and excludes swap/commission, so a side
    // sitting on its average is still down by those. Hiding that would make
    // the average read as "break even here" when it is not.
    await pump(tester, [
      leg(
        symbol: 'XAUUSD',
        direction: 'BUY',
        volume: 1.0,
        openPrice: 2000.0,
        floatingPnl: 4.0,
        swap: -6.0,
        commission: -1.0,
      ),
    ]);

    expect(find.textContaining('4.00 on price'), findsOneWidget);
    expect(find.textContaining('-7.00 in swap and commission'), findsOneWidget);
    expect(find.textContaining('-3.00 net'), findsOneWidget);
  });

  testWidgets('offers a per-side SL/TP control that reports which side was tapped', (tester) async {
    final tapped = <(String, OrderSide)>[];
    await pump(
      tester,
      [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
        leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 2),
      ],
      onModifySide: (symbol, side) => tapped.add((symbol, side)),
    );

    await tester.tap(find.byTooltip('Set SL/TP for these sells'));
    await tester.pumpAndSettle();

    expect(tapped, [('XAUUSD', OrderSide.sell)]);
  });

  testWidgets('hides the SL/TP control when no handler is given', (tester) async {
    // Hand-opened positions are reported read-only; every EA write path
    // refuses them, so offering the control would promise a refusal.
    await pump(tester, [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0),
    ]);
    expect(find.byIcon(Icons.tune), findsNothing);
  });

  testWidgets('says when the average covers only part of the position', (tester) async {
    await pump(tester, [
      leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
      leg(symbol: 'XAUUSD', direction: 'BUY', ticket: 2),
    ]);
    expect(find.textContaining('Average covers 1 of 2 fills'), findsOneWidget);
  });

  testWidgets('renders nothing at all when there is no usable data', (tester) async {
    await pump(tester, []);
    expect(find.byType(Card), findsNothing);
  });

  group('symbol breakeven auto-close control', () {
    testWidgets('hidden when no handler is given', (tester) async {
      await pump(tester, [
        leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0),
      ]);
      expect(find.text('Breakeven auto-close'), findsNothing);
    });

    testWidgets('shown once per symbol, not once per side', (tester) async {
      await pump(
        tester,
        [
          leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0, ticket: 1),
          leg(symbol: 'XAUUSD', direction: 'SELL', volume: 1.0, openPrice: 30.0, ticket: 2),
        ],
        onSetSymbolBreakevenClose: (_, __) {},
      );
      expect(find.text('Breakeven auto-close'), findsOneWidget);
    });

    testWidgets('reports not armed and toggling it on names the symbol', (tester) async {
      final armed = <(String, bool)>[];
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose: (symbol, enabled) => armed.add((symbol, enabled)),
      );

      expect(find.text('Not armed'), findsOneWidget);

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(armed, [('XAUUSD', true)]);
    });

    testWidgets('reads armed status, net and distance live rather than from the toggle', (tester) async {
      await pump(
        tester,
        [leg(symbol: 'XAUUSD', direction: 'BUY', volume: 1.0, openPrice: 20.0)],
        onSetSymbolBreakevenClose: (_, __) {},
        symbolBreakevenCloseStatus: (symbol) => symbol == 'XAUUSD'
            ? const SymbolBreakevenCloseStatus(
                symbol: 'XAUUSD',
                flatFloor: 2.0,
                spreadMult: 3.0,
                pctOfPrice: 0.001,
                net: 3.5,
                buffer: 5.0,
              )
            : null,
      );

      final switchWidget = tester.widget<Switch>(find.byType(Switch));
      expect(switchWidget.value, isTrue);
      expect(find.textContaining('Net 3.50'), findsOneWidget);
      expect(find.textContaining('1.50 to go'), findsOneWidget);
    });
  });
}
