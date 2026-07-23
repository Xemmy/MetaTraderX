import 'package:android_app/features/dashboard/widgets/emergency_actions_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget pumpable(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

  EmergencyActionsPanel buildPanel({
    bool connected = true,
    bool basketTargetEnabled = false,
    double? basketTargetMoney,
    bool basketEquityTrailEnabled = false,
    double? basketEquityTrailMoney,
    bool timeExitEnabled = false,
    int? timeExitMaxMinutes,
    VoidCallback? onCancelPendings,
    VoidCallback? onCloseAll,
    VoidCallback? onNukeAll,
    ValueChanged<double>? onScaleOut,
    void Function(bool, double?)? onSetBasketTarget,
    void Function(bool, double?)? onSetBasketEquityTrail,
    void Function(bool, int?)? onSetTimeExitRule,
  }) {
    return EmergencyActionsPanel(
      connected: connected,
      basketTargetEnabled: basketTargetEnabled,
      basketTargetMoney: basketTargetMoney,
      basketEquityTrailEnabled: basketEquityTrailEnabled,
      basketEquityTrailMoney: basketEquityTrailMoney,
      timeExitEnabled: timeExitEnabled,
      timeExitMaxMinutes: timeExitMaxMinutes,
      onCancelPendings: onCancelPendings,
      onCloseAll: onCloseAll,
      onNukeAll: onNukeAll,
      onScaleOut: onScaleOut,
      onSetBasketTarget: onSetBasketTarget,
      onSetBasketEquityTrail: onSetBasketEquityTrail,
      onSetTimeExitRule: onSetTimeExitRule,
    );
  }

  testWidgets('Cancel Pendings fires immediately, no confirmation dialog', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onCancelPendings: () => tapped = true)));

    await tester.tap(find.text('Cancel Pendings'));
    await tester.pump();

    expect(tapped, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('Close All requires confirmation before firing', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onCloseAll: () => tapped = true)));

    await tester.tap(find.text('Close All'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Close All?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Close All'));
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('Nuke All requires confirmation before firing', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onNukeAll: () => tapped = true)));

    await tester.tap(find.text('Nuke All'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Nuke All?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Nuke All').last);
    await tester.pumpAndSettle();

    expect(tapped, isTrue);
  });

  testWidgets('cancelling the confirmation dialog does not fire the action', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onCloseAll: () => tapped = true)));

    await tester.tap(find.text('Close All'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('arming Basket Target without a value shows an inline error instead of sending', (tester) async {
    var called = false;
    await tester.pumpWidget(pumpable(buildPanel(onSetBasketTarget: (_, __) => called = true)));

    await tester.tap(find.byType(Switch).first);
    await tester.pump();

    expect(called, isFalse);
    expect(find.text('Enter a positive amount first'), findsOneWidget);
  });

  testWidgets('arming Basket Target with a valid value sends enabled + parsed money', (tester) async {
    bool? sentEnabled;
    double? sentMoney;
    await tester.pumpWidget(pumpable(buildPanel(
      onSetBasketTarget: (enabled, money) {
        sentEnabled = enabled;
        sentMoney = money;
      },
    )));

    await tester.enterText(find.widgetWithText(TextField, 'Target (\$)'), '150');
    await tester.tap(find.byType(Switch).first);
    await tester.pump();

    expect(sentEnabled, isTrue);
    expect(sentMoney, 150.0);
  });

  testWidgets('disarming Basket Target sends enabled:false with no money', (tester) async {
    bool? sentEnabled;
    double? sentMoney = -1;
    await tester.pumpWidget(pumpable(buildPanel(
      basketTargetEnabled: true,
      basketTargetMoney: 100,
      onSetBasketTarget: (enabled, money) {
        sentEnabled = enabled;
        sentMoney = money;
      },
    )));

    await tester.tap(find.byType(Switch).first);
    await tester.pump();

    expect(sentEnabled, isFalse);
    expect(sentMoney, isNull);
  });

  testWidgets('Scale Out rejects an out-of-range percent without a confirmation dialog', (tester) async {
    var called = false;
    await tester.pumpWidget(pumpable(buildPanel(onScaleOut: (_) => called = true)));

    await tester.enterText(find.widgetWithText(TextField, 'Scale out %'), '150');
    await tester.tap(find.text('Scale Out'));
    await tester.pump();

    expect(called, isFalse);
    expect(find.text('Enter 1-100'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('Scale Out with a valid percent confirms then fires', (tester) async {
    double? sentPercent;
    await tester.pumpWidget(pumpable(buildPanel(onScaleOut: (p) => sentPercent = p)));

    await tester.enterText(find.widgetWithText(TextField, 'Scale out %'), '25');
    await tester.tap(find.text('Scale Out'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Scale Out').last);
    await tester.pumpAndSettle();

    expect(sentPercent, 25.0);
  });

  testWidgets('disconnected disables every action', (tester) async {
    await tester.pumpWidget(pumpable(buildPanel(connected: false)));

    final cancelButton = tester.widget<OutlinedButton>(
      find.ancestor(of: find.text('Cancel Pendings'), matching: find.byType(OutlinedButton)),
    );
    expect(cancelButton.onPressed, isNull);

    for (final s in tester.widgetList<Switch>(find.byType(Switch))) {
      expect(s.onChanged, isNull);
    }
  });
}
