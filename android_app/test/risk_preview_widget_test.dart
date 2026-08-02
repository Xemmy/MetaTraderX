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
      )),
    );

    expect(find.textContaining('0.30 (Open) +'), findsOneWidget);
    expect(find.textContaining('0.35 Lots'), findsOneWidget);
  });

  testWidgets('renders in the danger state without changing the underlying numbers', (tester) async {
    await tester.pumpWidget(
      wrap(const CumulativeRiskPreview(
        openLots: 0,
        pendingLots: 0,
        newLots: 0.10,
        activeRiskUsd: 0,
        newRiskUsd: 50.0,
        isDanger: true,
      )),
    );

    expect(find.textContaining('\$50.00'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
  });
}
