import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/features/positions/widgets/sheets/close_by_rank_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

BasketPosition leg(int ticket, double? openPrice, double volume, {OrderSide side = OrderSide.buy}) => BasketPosition(
  ticket: ticket,
  orderId: 'o$ticket',
  tranche: 'Grid-L1',
  symbol: 'XAUUSD',
  floatingPnl: 0,
  swap: 0,
  commission: 0,
  direction: side,
  volume: volume,
  openPrice: openPrice,
);

void main() {
  final xau = [leg(3, 4439, 0.5), leg(1, 4444, 1.0), leg(2, 4440, 0.5)];

  Widget pumpable({
    List<BasketPosition>? legs,
    bool Function(BasketPosition)? canCommand,
    void Function(List<int>, String)? onClose,
  }) => MaterialApp(
    home: Scaffold(
      body: CloseByRankSheet(
        symbol: 'XAUUSD',
        legs: legs ?? xau,
        currency: 'USD',
        enabled: true,
        canCommand: canCommand ?? (_) => true,
        onClose: onClose ?? (_, __) {},
      ),
    ),
  );

  testWidgets('Top 2 confirms first, then sends exactly the previewed tickets', (tester) async {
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

    await tester.tap(find.byTooltip('One more'));
    await tester.pump();
    expect(find.text('2 of 3'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Close 2 positions'));
    await tester.pumpAndSettle();
    expect(sent, isNull, reason: 'nothing may reach the EA before confirming');
    expect(find.text('Close Top 2?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Close Top 2'));
    await tester.pumpAndSettle();
    expect(sent, [1, 2]);
    expect(reason, 'CLOSE_TOP_2');
  });

  testWidgets('Bottom 1 picks the lowest entry', (tester) async {
    List<int>? sent;
    await tester.pumpWidget(pumpable(onClose: (t, _) => sent = t));

    await tester.tap(find.text('Bottom (lowest entry)'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Close 1 position'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Close Bottom 1'));
    await tester.pumpAndSettle();
    expect(sent, [3]);
  });

  testWidgets('a picked leg outside the command scope blocks the action', (tester) async {
    await tester.pumpWidget(pumpable(canCommand: (p) => p.ticket != 1));
    final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Close 1 position'));
    expect(button.onPressed, isNull);
    expect(find.textContaining('outside the Basket Command Scope'), findsOneWidget);
  });

  testWidgets('an unknown entry price blocks the action rather than ranking a partial ladder', (tester) async {
    await tester.pumpWidget(pumpable(legs: [...xau, leg(9, null, 0.1)]));
    final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Close 1 position'));
    expect(button.onPressed, isNull);
    expect(find.textContaining('does not report an entry price'), findsOneWidget);
  });

  testWidgets('typing a count selects that many legs and clamps to the ladder', (tester) async {
    await tester.pumpWidget(pumpable());
    await tester.enterText(find.byType(TextField), '2');
    await tester.pump();
    expect(find.widgetWithText(FilledButton, 'Close 2 positions'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '99');
    await tester.pump();
    expect(find.widgetWithText(FilledButton, 'Close 3 positions'), findsOneWidget);
    expect(find.text('3 of 3'), findsOneWidget);
  });

  testWidgets('All and Half chips pick quickly', (tester) async {
    await tester.pumpWidget(pumpable());
    await tester.tap(find.text('All'));
    await tester.pump();
    expect(find.widgetWithText(FilledButton, 'Close 3 positions'), findsOneWidget);
    await tester.tap(find.text('Half'));
    await tester.pump();
    expect(find.widgetWithText(FilledButton, 'Close 2 positions'), findsOneWidget);
  });

  testWidgets('both sides open offers a side toggle', (tester) async {
    await tester.pumpWidget(
      pumpable(
        legs: [
          ...xau,
          leg(8, 4450, 1.0, side: OrderSide.sell),
        ],
      ),
    );
    expect(find.text('Buys'), findsOneWidget);
    expect(find.text('Sells'), findsOneWidget);
    // Defaults to the side with more legs (the buys) -- 3 of them.
    expect(find.text('1 of 3'), findsOneWidget);
  });
}
