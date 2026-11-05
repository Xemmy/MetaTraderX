import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/main/state/selected_tab_provider.dart';
import 'package:android_app/features/positions/screens/positions_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('an empty Positions tab is not a dead end: Open a trade goes to Execution', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    final container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())]);
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: PositionsTab())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No open positions or pending orders.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('positions-empty-open-trade')));
    await tester.pump();
    expect(container.read(selectedTabProvider), kExecutionTabIndex);

    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });
}
