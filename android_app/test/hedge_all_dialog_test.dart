import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/features/positions/widgets/rescue_arm_dialog.dart';
import 'package:android_app/features/positions/widgets/unmanaged_position_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Hedge All confirmation printed a hard-coded "-$50, set by
/// InpRescueMaxLossMoney" although the shipped configs differ and 0 means no
/// automatic abort at all. It now states the EA's live limit through the
/// same text function as the single-position Rescue dialog.
void main() {
  BasketPosition losing(int ticket) => BasketPosition.fromJson({
        'ticket': ticket,
        'orderId': '',
        'tranche': 'Manual',
        'symbol': 'EURUSD',
        'floatingPnl': -150.0,
        'swap': 0.0,
        'commission': 0.0,
        'direction': 'BUY',
        'volume': 0.1,
        'isManaged': false,
        'magic': 0,
      });

  Future<void> openDialog(WidgetTester tester, {double? maxLossMoney}) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UnmanagedSectionHeader(
            count: 2,
            truncated: false,
            eligiblePositions: [losing(7001), losing(7002)],
            canHedge: true,
            hedgeUnavailableReason: '',
            showRescue: true,
            enabled: true,
            onHedgeAll: (_) {},
            maxLossMoney: maxLossMoney,
          ),
        ),
      ),
    );
    // OutlinedButton.icon builds a private subclass, so find by its label.
    await tester.tap(find.text('Hedge All (2)'));
    await tester.pumpAndSettle();
  }

  testWidgets('never prints the old hard-coded -\$50 figure', (tester) async {
    await openDialog(tester, maxLossMoney: 20);
    expect(find.textContaining('50'), findsNothing);
    expect(find.textContaining('InpRescueMaxLossMoney'), findsNothing);
    expect(find.textContaining('20.00 worse than where it starts'), findsOneWidget);
  });

  testWidgets('says plainly when the EA has no automatic abort (0)', (tester) async {
    await openDialog(tester, maxLossMoney: 0);
    expect(find.textContaining('No automatic abort is configured'), findsOneWidget);
  });

  testWidgets('does not invent a figure before the EA reports one', (tester) async {
    await openDialog(tester);
    expect(find.textContaining('has not reported that limit yet'), findsOneWidget);
  });

  test('the single and bulk dialogs share one wording', () {
    expect(rescueAbortText(20), contains('20.00 worse'));
    expect(rescueAbortText(20, plural: true), contains('each hedge'));
    expect(rescueAbortText(0), contains('this rescue'));
    expect(rescueAbortText(0, plural: true), contains('these rescues'));
  });
}
