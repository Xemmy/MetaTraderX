import 'package:android_app/app.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/settings_providers.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/onboarding/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const fakeSettings = BridgeSettings(
    wssUrl: 'wss://test.invalid:8443',
    hmacSecret: 'test-secret',
    allowInsecureCertificates: false,
  );

  // settingsProvider is overridden with resolved fake settings and
  // webSocketServiceProvider with an unconnected instance, so these tests
  // never touch the secure-storage platform channel or a real socket.
  Widget appWithFakeSocket() {
    return ProviderScope(
      overrides: [
        settingsProvider.overrideWith((ref) async => fakeSettings),
        webSocketServiceProvider.overrideWithValue(WebSocketService()),
      ],
      child: const MetaTraderXApp(),
    );
  }

  testWidgets('Dashboard renders all required sections', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.text('MetaTraderX'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);

    // Mode Toggle
    expect(find.text('Manual Execution'), findsOneWidget);
    expect(find.text('Auto-Strategy'), findsOneWidget);

    // Account Profile: auto-detected from ACCOUNT_INFO, nothing has
    // arrived yet in this test (no live socket).
    expect(find.text('Waiting for account...'), findsOneWidget);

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

    // New Order FAB is present but disabled while disconnected.
    expect(find.text('New Order'), findsOneWidget);
    final fab = tester.widget<FloatingActionButton>(find.byType(FloatingActionButton));
    expect(fab.onPressed, isNull);

    // Emergency Actions & Basket Control, and Recent Activity below it: no
    // TRADE_UPDATE has arrived yet (no live socket). Scroll further into the
    // sliver's cache extent first -- both are below the fold.
    await tester.drag(find.byType(ListView), const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(find.text('Emergency Actions & Basket Control'), findsOneWidget);
    expect(find.text('Cancel Pendings'), findsOneWidget);

    await tester.dragUntilVisible(
      find.text('Recent Activity'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    expect(find.text('Recent Activity'), findsOneWidget);
    expect(find.text('No trade activity yet.'), findsOneWidget);
  });

  testWidgets('Selecting a risk preset keeps the dashboard in a consistent state', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.tap(find.text('2.0%'));
    await tester.pump();

    // Still no live balance, so the preview keeps showing its waiting state
    // rather than crashing or showing stale data.
    expect(find.text('Waiting for live account data...'), findsOneWidget);
  });

  testWidgets('Shows the setup screen when no bridge settings are saved yet', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith((ref) async => null),
        ],
        child: const MetaTraderXApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SetupScreen), findsOneWidget);
    expect(find.text('Connect to your bridge'), findsOneWidget);
  });
}
