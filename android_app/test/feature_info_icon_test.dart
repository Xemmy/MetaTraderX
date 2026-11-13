import 'package:android_app/features/dashboard/widgets/feature_info_icon.dart';
import 'package:android_app/features/help/help_screen.dart';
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

  testWidgets('without a helpId the sheet has no Help link', (tester) async {
    await tester.pumpWidget(pumpable(const FeatureInfoIcon(title: 'X', explanation: 'Explains X')));
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();

    expect(find.text('More in Help'), findsNothing);
  });

  testWidgets('with a helpId, More in Help opens the glossary', (tester) async {
    await tester.pumpWidget(pumpable(const FeatureInfoIcon(
      title: 'Rescue Hedge',
      explanation: 'Explains it',
      helpId: 'rescue_hedge',
    )));
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More in Help'));
    await tester.pumpAndSettle();

    expect(find.byType(HelpScreen), findsOneWidget);
  });
}
