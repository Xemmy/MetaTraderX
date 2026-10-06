import 'package:android_app/core/models/modify_sl_tp.dart';
import 'package:android_app/features/positions/widgets/sheets/modify_sl_tp_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<ModifySlTpResult?> run(WidgetTester tester, Future<void> Function() interact, {bool showPips = true}) async {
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
                  builder: (_) => ModifySlTpSheet(title: 'EURUSD', showPipsFields: showPips),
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
      await tester.enterText(find.widgetWithText(TextField, r'Max loss ($, blank = unchanged)'), '50');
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
}
