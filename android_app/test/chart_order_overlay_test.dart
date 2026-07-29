import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/activity/widgets/chart_order_overlay.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
  });

  // No live socket in these tests, so DashboardState never gets a
  // symbolInfo/tick for "EURUSD" -- the overlay can only ever render its
  // "no live price" state here. Still a useful regression check: the
  // draggable-line math must not be reached (and must not crash) before a
  // real tick ever arrives, and the New Order flow must not require one to
  // activate.
  Widget appWithFakeSocket() {
    return ProviderScope(
      overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())],
      child: const MaterialApp(home: Scaffold(body: ChartOrderOverlay(symbol: 'EURUSD'))),
    );
  }

  testWidgets('shows the New Order FAB before activation', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.text('New Order'), findsOneWidget);
  });

  testWidgets('activating with no live tick shows the no-live-price banner instead of crashing', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.tap(find.text('New Order'));
    await tester.pumpAndSettle();

    expect(find.textContaining('No live price for EURUSD'), findsOneWidget);
    expect(find.text('Not connected'), findsOneWidget);
  });

  testWidgets('the BUY/SELL side toggle and close button appear once active', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.tap(find.text('New Order'));
    await tester.pumpAndSettle();

    expect(find.text('BUY'), findsWidgets);
    expect(find.text('SELL'), findsWidgets);
    expect(find.byIcon(Icons.close), findsOneWidget);
  });

  testWidgets('closing the overlay returns to the New Order FAB', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.tap(find.text('New Order'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(find.text('New Order'), findsOneWidget);
  });
}
