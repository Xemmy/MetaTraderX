import 'package:android_app/widgets/risk_preview_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('renders the [ Existing + New = Total ] breakdown for lots and risk', (tester) async {
    await tester.pumpWidget(
      wrap(const CumulativeRiskPreview(
        openLots: 0.30,
        pendingLots: 0.0,
        newLots: 0.10,
        activeRiskUsd: 120.0,
        newRiskUsd: 100.0,
      )),
    );

    // Exposure row: 0.30 (Open) + 0.10 (New) = 0.40 Lots Total
    expect(find.textContaining('0.30 (Open) +'), findsOneWidget);
    expect(find.textContaining('0.10 (New)'), findsOneWidget);
    expect(find.textContaining('0.40 Lots Total'), findsOneWidget);

    // Risk row: $120.00 (Active) + $100.00 (New) = $220.00
    expect(find.textContaining('\$120.00 (Active) +'), findsOneWidget);
    expect(find.textContaining('\$100.00 (New)'), findsOneWidget);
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
    expect(find.textContaining('0.35 Lots Total'), findsOneWidget);
  });
}
