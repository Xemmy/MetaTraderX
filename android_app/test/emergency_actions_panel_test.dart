import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/modify_sl_tp.dart';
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
    ValueChanged<double>? onScaleOut,
    void Function(bool, double?)? onSetBasketTarget,
    void Function(bool, double?)? onSetBasketEquityTrail,
    void Function(bool, int?)? onSetTimeExitRule,
    void Function(SlTpMode, double?, double?)? onModifyAccountSlTp,
    BasketCommandScope basketScope = BasketCommandScope.eaOnly,
  }) {
    return EmergencyActionsPanel(
      connected: connected,
      basketScope: basketScope,
      basketTargetEnabled: basketTargetEnabled,
      basketTargetMoney: basketTargetMoney,
      basketEquityTrailEnabled: basketEquityTrailEnabled,
      basketEquityTrailMoney: basketEquityTrailMoney,
      timeExitEnabled: timeExitEnabled,
      timeExitMaxMinutes: timeExitMaxMinutes,
      onCancelPendings: onCancelPendings,
      onScaleOut: onScaleOut,
      onSetBasketTarget: onSetBasketTarget,
      onSetBasketEquityTrail: onSetBasketEquityTrail,
      onSetTimeExitRule: onSetTimeExitRule,
      onModifyAccountSlTp: onModifyAccountSlTp,
    );
  }

  // Behaviour CHANGED deliberately. This previously asserted "fires
  // immediately, no confirmation dialog", written alongside the panel itself
  // in 70958d3. Cancel Pendings realizes no loss and closes no position, which
  // is why it originally went unguarded -- but it is not reversible either: a
  // cancelled grid ladder has to be redeployed, and its resting legs sat at
  // prices that may not come back. Every other command on this panel already
  // confirmed; this one now matches.
  testWidgets('Cancel Pendings confirms before wiping the resting orders', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onCancelPendings: () => tapped = true)));

    await tester.tap(find.text('Cancel Pendings'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse, reason: 'nothing may reach the EA before confirming');
    expect(find.text('Cancel Pendings?'), findsOneWidget);
    expect(find.textContaining('has to be redeployed'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Cancel Pendings'));
    await tester.pumpAndSettle();
    expect(tapped, isTrue);
  });

  testWidgets('dismissing the Cancel Pendings confirmation sends nothing', (tester) async {
    var tapped = false;
    await tester.pumpWidget(pumpable(buildPanel(onCancelPendings: () => tapped = true)));

    await tester.tap(find.text('Cancel Pendings'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
  });

  testWidgets('account-wide SL/TP defaults to Pips mode and validates positive numbers', (tester) async {
    SlTpMode? sentMode;
    double? sentSl;
    double? sentTp;
    await tester.pumpWidget(pumpable(buildPanel(
      onModifyAccountSlTp: (mode, sl, tp) {
        sentMode = mode;
        sentSl = sl;
        sentTp = tp;
      },
    )));

    await tester.enterText(find.widgetWithText(TextField, 'SL (pips)'), '20');
    await tester.enterText(find.widgetWithText(TextField, 'TP (pips)'), '40');
    await tester.tap(find.text('Apply to all positions'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Modify SL/TP for all positions'));
    await tester.pumpAndSettle();

    expect(sentMode, SlTpMode.pips);
    expect(sentSl, 20.0);
    expect(sentTp, 40.0);
  });

  testWidgets('switching to Price mode relabels fields and allows a TP of zero', (tester) async {
    SlTpMode? sentMode;
    double? sentTp;
    await tester.pumpWidget(pumpable(buildPanel(
      onModifyAccountSlTp: (mode, sl, tp) {
        sentMode = mode;
        sentTp = tp;
      },
    )));

    await tester.tap(find.descendant(of: find.byType(SegmentedButton<SlTpMode>), matching: find.text('Price')));
    await tester.pump();

    expect(find.widgetWithText(TextField, 'SL (price)'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'SL (price)'), '1.2345');
    await tester.enterText(find.widgetWithText(TextField, 'TP (price)'), '0');
    await tester.tap(find.text('Apply to all positions'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Modify SL/TP for all positions'));
    await tester.pumpAndSettle();

    expect(sentMode, SlTpMode.price);
    expect(sentTp, 0.0);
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

  group('copy follows the Basket Command Scope (the EA applies it to every rule here)', () {
    testWidgets('default scope names the EA\'s own trades and shows no warning', (tester) async {
      await tester.pumpWidget(pumpable(buildPanel(timeExitEnabled: true, timeExitMaxMinutes: 240)));
      expect(find.textContaining('closes any position the EA opened older than'), findsOneWidget);
      expect(find.textContaining('These rules also act on'), findsNothing);
    });

    testWidgets('a widened scope warns and names the hand-opened trades', (tester) async {
      await tester.pumpWidget(
        pumpable(
          buildPanel(
            basketScope: BasketCommandScope.eaAndManual,
            timeExitEnabled: true,
            timeExitMaxMinutes: 240,
            basketTargetEnabled: true,
            basketTargetMoney: 100,
          ),
        ),
      );
      expect(find.textContaining('These rules also act on positions the EA opened, plus your hand-opened trades'),
          findsOneWidget);
      expect(find.textContaining('closes any position the EA opened, plus your hand-opened trades older than'),
          findsOneWidget);
      expect(find.textContaining('this EA owns'), findsNothing);
    });

    testWidgets('the Cancel Pendings confirmation names the scope', (tester) async {
      await tester.pumpWidget(pumpable(buildPanel(basketScope: BasketCommandScope.all)));
      await tester.tap(find.text('Cancel Pendings'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(AlertDialog), matching: find.textContaining("including other EAs' trades")),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
    });
  });
}
