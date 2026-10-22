import 'package:android_app/core/models/modify_sl_tp.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/features/positions/widgets/sheets/modify_sl_tp_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<ModifySlTpResult?> run(
    WidgetTester tester,
    Future<void> Function() interact, {
    bool showPips = true,
    CombinedMoneyContext? combined,
  }) async {
    ModifySlTpResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showModalBottomSheet<ModifySlTpResult>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => ModifySlTpSheet(title: 'EURUSD', showPipsFields: showPips, combinedMoney: combined),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await interact();
    return result;
  }

  testWidgets(r'$ mode returns money amounts mapped to slMoney/tpMoney', (tester) async {
    final result = await run(tester, () async {
      await tester.tap(find.text(r'$'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, r'Stop ($: -100 = max loss, 100 = lock profit)'), '50');
      await tester.enterText(find.widgetWithText(TextField, r'Target profit ($, blank = unchanged)'), '120');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
    });
    expect(result!.mode, SlTpMode.money);
    expect(result.slMoney, 50);
    expect(result.tpMoney, 120);
    expect(result.wireSl, isNull);
    expect(result.wireTp, isNull);
  });

  testWidgets('typed -100 max loss is sent as positive 100', (tester) async {
    final result = await run(tester, () async {
      await tester.tap(find.text(r'$'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, r'Stop ($: -100 = max loss, 100 = lock profit)'), '-100');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
    });
    expect(result!.slMoney, 100);
  });

  testWidgets('flipping the sign chip to + locks the amount in as profit', (tester) async {
    final result = await run(tester, () async {
      await tester.tap(find.text(r'$'));
      await tester.pumpAndSettle();
      expect(find.text('−'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sl-sign-chip')));
      await tester.pump();
      expect(find.text('+'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, r'Stop ($: -100 = max loss, 100 = lock profit)'), '100');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
    });
    expect(result!.slMoney, 100);
    expect(result.slMoneySide, SlMoneySide.profit);
  });

  testWidgets('a negative max loss carries no profit side', (tester) async {
    final result = await run(tester, () async {
      await tester.tap(find.text(r'$'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, r'Stop ($: -100 = max loss, 100 = lock profit)'), '-100');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
    });
    expect(result!.slMoney, 100);
    expect(result.slMoneySide, isNull);
  });

  testWidgets(r'$ mode is available even when pips fields are hidden', (tester) async {
    await run(tester, () async {
      expect(find.text('Pips'), findsNothing);
      expect(find.text(r'$'), findsOneWidget);
    }, showPips: false);
  });

  testWidgets('money take profit of zero is rejected', (tester) async {
    final result = await run(tester, () async {
      await tester.tap(find.text(r'$'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, r'Target profit ($, blank = unchanged)'), '0');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.textContaining('must be a positive number'), findsOneWidget);
    });
    expect(result, isNull);
  });

  group('combined (per-pair) money', () {
    const info = SymbolInfo(
      name: 'US100.cash',
      digits: 2,
      point: 0.01,
      tickValue: 0.01,
      tickSize: 0.01,
      volumeMin: 0.01,
      volumeMax: 100,
      volumeStep: 0.01,
      spreadPoints: 100,
      contractSize: 1,
    );

    test('one shared price from the average entry, sized by total lots', () {
      const buy = CombinedMoneyContext(
        avgEntry: 30005.64,
        totalVolume: 167,
        isBuy: true,
        legCount: 32,
        symbolInfo: info,
      );
      // 500 / (167 lots * 0.01/0.01) = 2.994 -> 2.99 (one tick = 0.01)
      expect(buy.previewPrice(500, isStop: true), closeTo(30002.65, 1e-9));
      expect(buy.previewPrice(500, isStop: false), closeTo(30008.63, 1e-9));
      const sell = CombinedMoneyContext(
        avgEntry: 30005.64,
        totalVolume: 167,
        isBuy: false,
        legCount: 32,
        symbolInfo: info,
      );
      expect(sell.previewPrice(500, isStop: true), closeTo(30008.63, 1e-9));
      expect(sell.previewPrice(500, isStop: false), closeTo(30002.65, 1e-9));
    });

    test('a profit-locking stop sits on the target side of the entry', () {
      const sell = CombinedMoneyContext(
        avgEntry: 30005.64,
        totalVolume: 167,
        isBuy: false,
        legCount: 32,
        symbolInfo: info,
      );
      expect(sell.previewPrice(500, isStop: true, lockProfit: true), closeTo(30002.65, 1e-9));
      const buy = CombinedMoneyContext(
        avgEntry: 30005.64,
        totalVolume: 167,
        isBuy: true,
        legCount: 32,
        symbolInfo: info,
      );
      expect(buy.previewPrice(500, isStop: true, lockProfit: true), closeTo(30008.63, 1e-9));
    });

    test('no preview without symbol info', () {
      const ctx = CombinedMoneyContext(avgEntry: 30005.64, totalVolume: 167, isBuy: true, legCount: 32);
      expect(ctx.previewPrice(500, isStop: true), isNull);
    });

    testWidgets(r'$ mode explains the shared price and previews it', (tester) async {
      await run(
        tester,
        () async {
          await tester.tap(find.text(r'$'));
          await tester.pumpAndSettle();
          expect(find.textContaining('One price for the whole BUY side'), findsOneWidget);
          await tester.enterText(find.widgetWithText(TextField, r'Stop ($: -100 = max loss, 100 = lock profit)'), '500');
          await tester.pump();
          expect(find.text('≈ SL 30002.65 for all 32'), findsOneWidget);
        },
        combined: const CombinedMoneyContext(
          avgEntry: 30005.64,
          totalVolume: 167,
          isBuy: true,
          legCount: 32,
          symbolInfo: info,
        ),
      );
    });
  });
}
