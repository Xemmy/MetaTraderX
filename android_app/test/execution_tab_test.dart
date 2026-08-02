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

  // No live socket in these tests, so DashboardState never gets a
  // connection, a live tick, or a strategy recommendation.
  Widget appWithFakeSocket() {
    return ProviderScope(
      overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())],
      child: const MaterialApp(home: Scaffold(body: ExecutionTab())),
    );
  }

  testWidgets('renders as a single unified Command Bar ticket, no sub-tabs', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // The old TabBar (Command Bar / Market Order / Strategy X Grid /
    // Scalping) and its "Analyzing market conditions" card are both gone.
    expect(find.text('Market Order'), findsNothing);
    expect(find.text('Strategy X Grid'), findsNothing);
    expect(find.text('Analyzing market conditions'), findsNothing);

    // The Command Bar's own content renders directly.
    expect(find.text('BUY'), findsOneWidget);
    expect(find.text('SELL'), findsOneWidget);
  });

  testWidgets('shows the Drawdown Left badge instead of the recommendation card', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // No REGIME_SNAPSHOT reply ever arrives without a live socket, so the
    // badge renders its waiting state rather than crashing.
    expect(find.textContaining('Drawdown Left'), findsOneWidget);
  });

  testWidgets('Buy/Sell buttons stay disabled with no connection', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    final buyButton = tester.widget<FilledButton>(
      find.ancestor(of: find.text('BUY'), matching: find.byType(FilledButton)),
    );
    expect(buyButton.onPressed, isNull);
  });
}
