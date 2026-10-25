import 'package:android_app/features/activity/widgets/alerts_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget pumpable(Widget child) => ProviderScope(child: MaterialApp(home: Scaffold(body: child)));

  testWidgets('the rule-creation sheet states the closed-app delivery caveat', (tester) async {
    await tester.pumpWidget(pumpable(const AlertsPanel()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Add alert'));
    await tester.pumpAndSettle();

    expect(find.text('New alert'), findsOneWidget);
    expect(
      find.textContaining('only told if Telegram or Discord is set up'),
      findsOneWidget,
    );
  });

  testWidgets('a symbol and threshold produce a listed rule', (tester) async {
    await tester.pumpWidget(pumpable(const AlertsPanel()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Add alert'));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Symbol'), 'eurusd');
    await tester.enterText(find.widgetWithText(TextField, 'Price level'), '1.2345');
    await tester.tap(find.text('Add alert').last);
    await tester.pumpAndSettle();

    expect(find.textContaining('EURUSD'), findsOneWidget);
    expect(find.textContaining('No alerts yet'), findsNothing);
  });
}
