import 'package:android_app/app.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // WebSocketService is overridden with an unconnected instance so these
  // tests never touch a real socket (no bridge is running in CI/test).
  Widget appWithFakeSocket() {
    return ProviderScope(
      overrides: [
        webSocketServiceProvider.overrideWithValue(WebSocketService()),
      ],
      child: const MetaTraderXApp(),
    );
  }

  testWidgets('Dashboard renders all required sections', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pump();

    expect(find.text('MetaTraderX'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);

    // Mode Toggle
    expect(find.text('Manual Execution'), findsOneWidget);
    expect(find.text('Auto-Strategy'), findsOneWidget);

    // Account Profile Selector
    expect(find.text('Exness'), findsOneWidget);
    expect(find.text('FTMO'), findsOneWidget);
    expect(find.text('JustMarkets'), findsOneWidget);

    // Risk Presets
    expect(find.text('0.5%'), findsOneWidget);
    expect(find.text('1.0%'), findsOneWidget);
    expect(find.text('2.0%'), findsOneWidget);

    // Tranche Breakdown Preview: no ACCOUNT_INFO has arrived yet (no live
    // socket in this test), so it should show its waiting state rather
    // than tranche rows. The 50/30/20 split math itself is covered by
    // tranche_splitter_test.dart.
    expect(find.text('Tranche Breakdown Preview'), findsOneWidget);
    expect(find.text('Waiting for live account data...'), findsOneWidget);
  });

  testWidgets('Selecting a risk preset keeps the dashboard in a consistent state', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pump();

    await tester.tap(find.text('2.0%'));
    await tester.pump();

    // Still no live balance, so the preview keeps showing its waiting state
    // rather than crashing or showing stale data.
    expect(find.text('Waiting for live account data...'), findsOneWidget);
  });
}
