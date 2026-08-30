import 'package:android_app/widgets/risk_preview_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('renders the single-line Exposure/Max Risk pill', (tester) async {
    await tester.pumpWidget(
      wrap(const CumulativeRiskPreview(
        openLots: 0.30,
        pendingLots: 0.0,
        newLots: 0.10,
        activeRiskUsd: 120.0,
        newRiskUsd: 100.0,
        currency: 'USD',
      )),
    );

    expect(find.textContaining('Exposure: '), findsOneWidget);
    expect(find.textContaining('0.30 (Open) +'), findsOneWidget);
    expect(find.textContaining('0.10 (New)'), findsOneWidget);
    expect(find.textContaining('0.40 Lots'), findsOneWidget);
    expect(find.textContaining('Max Risk: '), findsOneWidget);
    expect(find.textContaining('\$220.00'), findsOneWidget);
  });

  testWidgets('folds pending lots into the existing-lots figure', (tester) async {
    await tester.pumpWidget(
      wrap(const CumulativeRiskPreview(
        openLots: 0.20,
        pendingLots: 0.10,
        newLots: 0.05,
        activeRiskUsd: 0,
        newRiskUsd: 0,
        currency: 'USD',
      )),
    );

    // The label names both halves once pending lots actually contribute:
    // BASKET_STATUS now reports working orders, so this figure is no longer
    // open volume alone the way it was when pendingLots was always 0.
    expect(find.textContaining('0.30 (Open+Pending) +'), findsOneWidget);
    expect(find.textContaining('0.35 Lots'), findsOneWidget);
  });

  testWidgets('keeps the plain (Open) label when nothing is resting', (tester) async {
    await tester.pumpWidget(
      wrap(const CumulativeRiskPreview(
        openLots: 0.20,
        pendingLots: 0,
        newLots: 0.05,
        activeRiskUsd: 0,
        newRiskUsd: 0,
        currency: 'USD',
      )),
    );

    expect(find.textContaining('0.20 (Open) +'), findsOneWidget);
  });

  testWidgets('renders in the danger state without changing the underlying numbers', (tester) async {
    await tester.pumpWidget(
      wrap(const CumulativeRiskPreview(
        openLots: 0,
        pendingLots: 0,
        newLots: 0.10,
        activeRiskUsd: 0,
        newRiskUsd: 50.0,
        currency: 'USD',
        isDanger: true,
      )),
    );

    expect(find.textContaining('\$50.00'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
  });
}
