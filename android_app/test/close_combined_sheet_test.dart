import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/utils/rank_legs.dart';
import 'package:android_app/features/positions/widgets/pair_averages_section.dart';
import 'package:android_app/features/positions/widgets/sheets/close_combined_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

BasketPosition leg(
  int ticket, {
  String symbol = 'XAUUSD',
  OrderSide side = OrderSide.buy,
  bool managed = true,
  double volume = 0.1,
  double openPrice = 4440,
}) => BasketPosition(
  ticket: ticket,
  orderId: managed ? 'o$ticket' : '',
  tranche: managed ? 'Grid-L1' : 'Manual',
  symbol: symbol,
  floatingPnl: 0,
  swap: 0,
  commission: 0,
  direction: side,
  volume: volume,
  openPrice: openPrice,
  isManaged: managed,
  magic: managed ? 123 : 0,
);

void main() {
  // XAUUSD: both sides blended (EA + hand on each); EURUSD: buy only.
  final legs = [
    leg(1),
    leg(2, managed: false),
    leg(3, side: OrderSide.sell),
    leg(4, side: OrderSide.sell, managed: false),
    leg(5, symbol: 'EURUSD', openPrice: 1.1),
    leg(6, symbol: 'EURUSD', openPrice: 1.1, managed: false),
  ];

  Widget pumpable({
    String? symbol,
    List<BasketPosition>? positions,
    bool Function(BasketPosition)? canCommand,
    void Function(List<int>, String)? onClose,
    bool enabled = true,
  }) => MaterialApp(
    home: Scaffold(
      body: CloseCombinedSheet(
        symbol: symbol,
        legs: positions ?? (symbol == null ? legs : legs.where((p) => p.symbol == symbol).toList()),
        currency: 'USD',
        enabled: enabled,
        canCommand: canCommand ?? (_) => true,
        onClose: onClose ?? (_, __) {},
      ),
    ),
  );

  testWidgets('close all confirms first, then sends every combined ticket', (tester) async {
    List<int>? sent;
    String? reason;
    await tester.pumpWidget(
      pumpable(
        onClose: (t, r) {
          sent = t;
          reason = r;
        },
      ),
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Close 6 positions'));
    await tester.pumpAndSettle();
    expect(sent, isNull, reason: 'nothing may reach the EA before confirming');
    expect(find.text('Close 6 positions?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Close 6 positions').last);
    await tester.pumpAndSettle();
    expect(sent, unorderedEquals([1, 2, 3, 4, 5, 6]));
    expect(reason, 'CLOSE_COMBINED_ALL');
  });

  testWidgets('per pair, Buys only sends that pair\'s buy legs (EA + hand)', (tester) async {
    List<int>? sent;
    String? reason;
    await tester.pumpWidget(
      pumpable(
        symbol: 'XAUUSD',
        onClose: (t, r) {
          sent = t;
          reason = r;
        },
      ),
    );

    await tester.tap(find.text('Buys'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Close 2 positions'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Close 2 positions').last);
    await tester.pumpAndSettle();
    expect(sent, [1, 2]);
    expect(reason, 'CLOSE_COMBINED_XAUUSD_BUY');
  });

  testWidgets('one out-of-scope leg blocks the whole action', (tester) async {
    var called = false;
    await tester.pumpWidget(pumpable(canCommand: (p) => p.isManaged, onClose: (_, __) => called = true));

    final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Close 6 positions'));
    expect(button.onPressed, isNull);
    expect(find.textContaining('outside the Basket Command Scope'), findsOneWidget);
    expect(called, isFalse);
  });

  testWidgets('disconnected disables the button', (tester) async {
    await tester.pumpWidget(pumpable(enabled: false));
    final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Close 6 positions'));
    expect(button.onPressed, isNull);
  });

  group('chunkTickets', () {
    test('empty yields no batches', () => expect(chunkTickets(const []), isEmpty));
    test('exactly 50 is one batch', () => expect(chunkTickets(List.generate(50, (i) => i + 1)).length, 1));
    test('51 splits 50 + 1, order kept', () {
      final batches = chunkTickets(List.generate(51, (i) => i + 1));
      expect(batches.map((b) => b.length), [50, 1]);
      expect(batches.last, [51]);
    });
    test('120 splits 50/50/20 and loses nothing', () {
      final tickets = List.generate(120, (i) => i + 1);
      final batches = chunkTickets(tickets);
      expect(batches.map((b) => b.length), [50, 50, 20]);
      expect(batches.expand((b) => b).toList(), tickets);
    });
  });

  group('PairAveragesSection close controls', () {
    Future<void> pumpSection(
      WidgetTester tester, {
      VoidCallback? onCloseAll,
      void Function(String)? onClosePair,
      bool enabled = true,
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PairAveragesSection(
              positions: legs,
              title: 'combined',
              enabled: enabled,
              initiallyExpanded: true,
              onCloseAll: onCloseAll,
              onClosePair: onClosePair,
            ),
          ),
        ),
      ),
    );

    testWidgets('hidden without callbacks', (tester) async {
      await pumpSection(tester);
      expect(find.text('Close all…'), findsNothing);
      expect(find.text('Close XAUUSD…'), findsNothing);
    });

    testWidgets('shown and wired with callbacks', (tester) async {
      var all = 0;
      final pairs = <String>[];
      await pumpSection(tester, onCloseAll: () => all++, onClosePair: pairs.add);
      await tester.tap(find.text('Close all…'));
      await tester.tap(find.text('Close EURUSD…'));
      expect(all, 1);
      expect(pairs, ['EURUSD']);
    });

    testWidgets('disabled when not enabled', (tester) async {
      var all = 0;
      await pumpSection(tester, enabled: false, onCloseAll: () => all++, onClosePair: (_) {});
      await tester.tap(find.text('Close all…'));
      await tester.tap(find.text('Close XAUUSD…'));
      expect(all, 0);
    });
  });
}
