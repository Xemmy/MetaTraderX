import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/modify_sl_tp.dart';
import 'package:android_app/core/models/tp_ladder.dart';
import 'package:android_app/features/positions/widgets/sheets/tp_ladder_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<TpLadderResult?> pump(
    WidgetTester tester, {
    OrderSide direction = OrderSide.buy,
    List<TpLadderLevel> initialLevels = const [],
  }) async {
    TpLadderResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showModalBottomSheet<TpLadderResult>(
                context: context,
                isScrollControlled: true,
                builder: (_) => TpLadderSheet(
                  title: 'XAUUSD · BUY Take-Profit Ladder',
                  direction: direction,
                  initialLevels: initialLevels,
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return result;
  }

  Future<void> fillRow(WidgetTester tester, int row, {required String value, required String percent}) async {
    await tester.enterText(find.byType(TextField).at(row * 2), value);
    await tester.enterText(find.byType(TextField).at(row * 2 + 1), percent);
  }

  testWidgets('starts with one empty row', (tester) async {
    await pump(tester);
    expect(find.text('TP1'), findsOneWidget);
    expect(find.text('TP2'), findsNothing);
  });

  testWidgets('Add level grows up to the 3-level cap, then hides the button', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Add level'));
    await tester.pump();
    await tester.tap(find.text('Add level'));
    await tester.pump();
    expect(find.text('TP1'), findsOneWidget);
    expect(find.text('TP2'), findsOneWidget);
    expect(find.text('TP3'), findsOneWidget);
    expect(find.text('Add level'), findsNothing);
  });

  testWidgets('removing the only row leaves zero rows and relabels Apply to Clear ladder', (tester) async {
    await pump(tester);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.text('TP1'), findsNothing);
    expect(find.text('Clear ladder'), findsOneWidget);
  });

  testWidgets('submitting with zero rows returns an empty levels list (clears)', (tester) async {
    late TpLadderResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showModalBottomSheet<TpLadderResult>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const TpLadderSheet(title: 't', direction: OrderSide.buy),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    await tester.tap(find.text('Clear ladder'));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.levels, isEmpty);
  });

  testWidgets('rejects a row missing its percent', (tester) async {
    await pump(tester);
    await fillRow(tester, 0, value: '2010', percent: '');
    await tester.tap(find.text('Apply'));
    await tester.pump();
    expect(find.textContaining('needs both'), findsOneWidget);
  });

  testWidgets('rejects a non-positive value', (tester) async {
    await pump(tester);
    await fillRow(tester, 0, value: '0', percent: '50');
    await tester.tap(find.text('Apply'));
    await tester.pump();
    expect(find.textContaining('must be a positive number'), findsOneWidget);
  });

  testWidgets('rejects a percent outside (0, 100]', (tester) async {
    await pump(tester);
    await fillRow(tester, 0, value: '2010', percent: '101');
    await tester.tap(find.text('Apply'));
    await tester.pump();
    expect(find.textContaining('greater than 0 and at most 100'), findsOneWidget);
  });

  testWidgets('BUY: rejects TP2 not beyond TP1', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Add level'));
    await tester.pump();
    await fillRow(tester, 0, value: '2010', percent: '50');
    await fillRow(tester, 1, value: '2005', percent: '50');
    await tester.tap(find.text('Apply'));
    await tester.pump();
    expect(find.textContaining('must be further from entry than TP1'), findsOneWidget);
  });

  testWidgets('a valid BUY ladder submits price mode levels in row order', (tester) async {
    late TpLadderResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showModalBottomSheet<TpLadderResult>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const TpLadderSheet(title: 't', direction: OrderSide.buy),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add level'));
    await tester.pump();
    await fillRow(tester, 0, value: '2010', percent: '50');
    await fillRow(tester, 1, value: '2020', percent: '50');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.mode, SlTpMode.price);
    expect(result!.levels.map((l) => l.price), [2010.0, 2020.0]);
    expect(result!.levels.map((l) => l.percent), [50.0, 50.0]);
  });

  testWidgets('pips mode: each row is read as a distance, not a price', (tester) async {
    late TpLadderResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showModalBottomSheet<TpLadderResult>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const TpLadderSheet(title: 't', direction: OrderSide.sell),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pips'));
    await tester.pump();
    await fillRow(tester, 0, value: '50', percent: '100');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(result!.mode, SlTpMode.pips);
    expect(result!.levels.single.pips, 50.0);
    expect(result!.levels.single.price, isNull);
  });

  testWidgets('pre-fills rows from initialLevels', (tester) async {
    await pump(
      tester,
      initialLevels: [TpLadderLevel(price: 2010.0, percent: 40), TpLadderLevel(price: 2020.0, percent: 60)],
    );
    expect(find.text('TP1'), findsOneWidget);
    expect(find.text('TP2'), findsOneWidget);
    expect(find.widgetWithText(TextField, '2010.0'), findsOneWidget);
    expect(find.widgetWithText(TextField, '40.0'), findsOneWidget);
  });
}
