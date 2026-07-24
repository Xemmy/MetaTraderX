import 'package:android_app/features/dashboard/widgets/feature_info_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget pumpable(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('tapping the icon shows title and explanation in a bottom sheet', (tester) async {
    await tester.pumpWidget(pumpable(const FeatureInfoIcon(
      title: 'Basket Target',
      explanation: 'Flattens the whole basket once floating profit hits your target.',
    )));

    expect(find.text('Basket Target'), findsNothing);

    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();

    expect(find.text('Basket Target'), findsOneWidget);
    expect(find.text('Flattens the whole basket once floating profit hits your target.'), findsOneWidget);
    expect(find.text('Example'), findsNothing);
  });

  testWidgets('shows the worked example when provided', (tester) async {
    await tester.pumpWidget(pumpable(const FeatureInfoIcon(
      title: 'Basket Equity Trail',
      explanation: 'Trails the basket profit peak and flattens on pullback.',
      example: 'Peak \$100, trail \$30 -> flattens once profit drops to \$70.',
    )));

    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();

    expect(find.text('Example'), findsOneWidget);
    expect(find.text('Peak \$100, trail \$30 -> flattens once profit drops to \$70.'), findsOneWidget);
  });
}
