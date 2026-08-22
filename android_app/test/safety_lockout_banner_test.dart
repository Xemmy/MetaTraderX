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

  const status = EmergencyHaltStatus(
    reason: 'MAX_DRAWDOWN',
    equity: 8500,
    peakEquity: 10000,
    drawdownPercent: 15.3,
    maxDrawdownPercent: 15.0,
    timestamp: 1700000000000,
  );

  testWidgets('hides the Reset button when no onReset is supplied', (tester) async {
    await tester.pumpWidget(pumpable(const SafetyLockoutBanner(status: status)));
    expect(find.widgetWithText(TextButton, 'Reset'), findsNothing);
  });

  testWidgets('Reset only fires after the confirmation dialog is accepted', (tester) async {
    var resets = 0;
    await tester.pumpWidget(pumpable(SafetyLockoutBanner(status: status, onReset: () => resets++)));

    await tester.tap(find.widgetWithText(TextButton, 'Reset'));
    await tester.pumpAndSettle();

    // The dialog shows the equity it will re-arm from and the resulting
    // floor -- 8500 * (1 - 15/100) = 7225.
    expect(find.text('Reset safety lockout?'), findsOneWidget);
    expect(find.textContaining('8500.00'), findsOneWidget);
    expect(find.textContaining('7225.00'), findsOneWidget);
    expect(resets, 0, reason: 'must not fire before the trader confirms');

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(resets, 0);

    await tester.tap(find.widgetWithText(TextButton, 'Reset'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
    await tester.pumpAndSettle();
    expect(resets, 1);
  });

  testWidgets('prefers live equity over the frozen halt-time equity for the new floor', (tester) async {
    await tester.pumpWidget(pumpable(SafetyLockoutBanner(status: status, liveEquity: 9000, onReset: () {})));

    await tester.tap(find.widgetWithText(TextButton, 'Reset'));
    await tester.pumpAndSettle();

    // 9000 * (1 - 15/100) = 7650, not the 7225 the stale 8500 would give.
    expect(find.textContaining('9000.00'), findsOneWidget);
    expect(find.textContaining('7650.00'), findsOneWidget);
  });

  // A real trip can never carry a 0 maxDrawdownPercent -- the EA's own
  // CheckEquityKillSwitch early-returns before firing while disabled -- so a
  // 0 here can only be EmergencyHaltStatus.fromJson's `?? 0` fallback for a
  // field an older EA build omitted. Regression coverage for the "floor
  // equals equity, re-arms instantly" landmine docs/DRAWDOWN_AND_LOTCAP_PLAN.md
  // flagged at this exact line.
  const unknownLimitStatus = EmergencyHaltStatus(
    reason: 'MAX_DRAWDOWN',
    equity: 8500,
    peakEquity: 10000,
    drawdownPercent: 15.3,
    maxDrawdownPercent: 0,
    timestamp: 1700000000000,
  );

  testWidgets('omits a fabricated "limit 0.0%" when the ceiling that fired was not reported', (tester) async {
    await tester.pumpWidget(pumpable(const SafetyLockoutBanner(status: unknownLimitStatus)));

    expect(find.textContaining('15.3% drawdown'), findsOneWidget);
    expect(find.textContaining('limit'), findsNothing);
  });

  testWidgets('does not promise a "new floor" equal to current equity when the ceiling is unknown', (tester) async {
    await tester.pumpWidget(pumpable(SafetyLockoutBanner(status: unknownLimitStatus, onReset: () {})));

    await tester.tap(find.widgetWithText(TextButton, 'Reset'));
    await tester.pumpAndSettle();

    expect(find.text('New floor'), findsNothing);
    expect(find.textContaining('did not report the ceiling'), findsOneWidget);
  });
}
