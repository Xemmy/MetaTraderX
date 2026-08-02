import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/execution/screens/execution_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
  });

  // No live socket in these tests, so DashboardState never gets a balance or
  // symbolInfo -- the Order Breakdown card can only ever render its "not
  // enough data yet" state here. That's still a useful regression check: it
  // must not crash, and it must not falsely report "lot size below minimum"
  // when there's no data to compute one from.
  Widget appWithFakeSocket() {
    return ProviderScope(
      overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())],
      child: const MaterialApp(home: Scaffold(body: ExecutionTab())),
    );
  }

  /// The Order Breakdown card sits below the fold: the tab bar and the
  /// Smart Strategy Recommendation card above it (see
  /// execution_tab.dart/recommendation_card.dart) leave the form's viewport
  /// short enough that the sliver hasn't built it yet on first pump.
  Future<void> scrollToOrderBreakdown(WidgetTester tester) async {
    await tester.drag(find.byType(ListView).first, const Offset(0, -400));
    await tester.pumpAndSettle();
  }

  /// The Command Bar Execution screen is the default tab; these tests
  /// exercise the detailed Market Order form specifically, so switch to it
  /// first.
  Future<void> openMarketOrderTab(WidgetTester tester) async {
    await tester.tap(find.text('Market Order'));
    await tester.pumpAndSettle();
  }

  testWidgets('Order Breakdown card renders its waiting state with no live data', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();
    await openMarketOrderTab(tester);
    await scrollToOrderBreakdown(tester);

    expect(find.text('Order Breakdown'), findsOneWidget);
    expect(find.text('Enter a stop loss to see the calculated position size.'), findsOneWidget);
    expect(find.text('Risk/SL ratio yields lot size below broker minimum.'), findsNothing);
  });

  testWidgets('Review Order button reflects disconnected state, not a lot-size block, with no data', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();
    await openMarketOrderTab(tester);

    // The button is below the fold; scroll it into the sliver's cache extent.
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(find.text('Not connected'), findsOneWidget);
    expect(find.text('Lot size below minimum'), findsNothing);
  });

  testWidgets('typing a stop loss does not crash the breakdown card without live symbol data', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();
    await openMarketOrderTab(tester);

    await tester.enterText(find.widgetWithText(TextFormField, 'Stop loss (price)'), '150');
    await tester.pump();
    await scrollToOrderBreakdown(tester);

    // Still no symbolInfo/balance/tick to compute from -- stays in the
    // waiting state rather than throwing.
    expect(find.text('Enter a stop loss to see the calculated position size.'), findsOneWidget);
  });
}
