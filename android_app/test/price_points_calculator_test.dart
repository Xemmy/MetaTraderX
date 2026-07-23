import 'package:android_app/features/dashboard/widgets/price_points_calculator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('editing Points updates Price, formatted to the given digit count', (tester) async {
    await tester.pumpWidget(
      wrap(const PricePointsCalculator(referencePrice: 1.10000, point: 0.00001, digits: 5)),
    );

    final pointsField = find.widgetWithText(TextField, 'Points');
    await tester.enterText(pointsField, '200');
    await tester.pump();

    final priceField = tester.widget<TextField>(find.widgetWithText(TextField, 'Price'));
    expect(priceField.controller?.text, '1.10200');
  });

  testWidgets('editing Price updates Points and flips direction below the reference', (tester) async {
    await tester.pumpWidget(
      wrap(const PricePointsCalculator(referencePrice: 1.10000, point: 0.00001, digits: 5)),
    );

    final priceField = find.widgetWithText(TextField, 'Price');
    await tester.enterText(priceField, '1.09800');
    await tester.pump();

    final pointsField = tester.widget<TextField>(find.widgetWithText(TextField, 'Points'));
    expect(pointsField.controller?.text, '200.0');
    expect(find.text('Below reference'), findsOneWidget);
  });

  testWidgets('formats a 3-decimal (JPY-style) pair correctly', (tester) async {
    await tester.pumpWidget(
      wrap(const PricePointsCalculator(referencePrice: 150.000, point: 0.001, digits: 3)),
    );

    final pointsField = find.widgetWithText(TextField, 'Points');
    await tester.enterText(pointsField, '300');
    await tester.pump();

    final priceField = tester.widget<TextField>(find.widgetWithText(TextField, 'Price'));
    expect(priceField.controller?.text, '150.300');
  });
}
