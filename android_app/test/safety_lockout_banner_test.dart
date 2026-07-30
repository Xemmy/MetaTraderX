import 'package:android_app/core/models/emergency_halt.dart';
import 'package:android_app/features/activity/widgets/safety_lockout_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget pumpable(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('shows the reason and drawdown/limit figures', (tester) async {
    await tester.pumpWidget(pumpable(const SafetyLockoutBanner(
      status: EmergencyHaltStatus(
        reason: 'MAX_DRAWDOWN',
        equity: 8500,
        peakEquity: 10000,
        drawdownPercent: 15.3,
        maxDrawdownPercent: 15.0,
        timestamp: 1700000000000,
      ),
    )));

    expect(find.textContaining('SAFETY LOCKOUT ACTIVE'), findsOneWidget);
    expect(find.textContaining('MAX_DRAWDOWN'), findsOneWidget);
    expect(find.textContaining('15.3% drawdown'), findsOneWidget);
    expect(find.textContaining('limit 15.0%'), findsOneWidget);
  });
}
