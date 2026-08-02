import 'package:android_app/app.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/settings_providers.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/onboarding/screens/setup_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const fakeSettings = BridgeSettings(
    wssUrl: 'wss://test.invalid:8443',
    hmacSecret: 'test-secret',
    allowInsecureCertificates: false,
  );

  setUp(() {
    // FeatureFlagsNotifier reads SharedPreferences on first use (Settings
    // tab / Dynamic Visibility Engine); avoid a MissingPluginException by
    // giving it an empty (defaults-only) mock store.
    SharedPreferences.setMockInitialValues(const {});
  });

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

  testWidgets('Dashboard tab renders all required sections', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.text('Dashboard'), findsWidgets);
    expect(find.text('Disconnected'), findsOneWidget);

    // Account Profile: auto-detected from ACCOUNT_INFO, nothing has
    // arrived yet in this test (no live socket).
    expect(find.text('Waiting for account...'), findsOneWidget);

    // No accounts known yet -- the AppBar's account selector shows its
    // empty-state label, and the Dashboard's Account Hub shows its own
    // waiting message instead of any account cards.
    expect(find.text('No accounts'), findsOneWidget);
    expect(find.text('Waiting for a connected account...'), findsOneWidget);

    // Global Basket Breakeven and Auto-Strategy (the single master switch
    // for the EA's autonomous entry logic -- strategy selection itself
    // always happens on Execution) are both below the fold, Auto-Strategy
    // being the last section on the tab.
    await tester.drag(find.byType(ListView).first, const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(find.text('Global Basket Breakeven'), findsOneWidget);
    expect(find.text('Auto-Strategy'), findsOneWidget);
  });

  testWidgets('Positions tab shows the Emergency Actions and Basket Control panels at the top', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Positions'));
    await tester.pumpAndSettle();

    // Both panels are collapsed by default to prevent accidental triggers.
    expect(find.text('Emergency Actions'), findsOneWidget);
    expect(find.text('Basket Control'), findsOneWidget);
    expect(find.text('Cancel Pendings'), findsNothing);

    await tester.tap(find.text('Basket Control'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel Pendings'), findsOneWidget);

    // "No open positions." is below the Emergency Actions/Basket Control panels.
    await tester.dragUntilVisible(
      find.text('No open positions.'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    expect(find.text('No open positions.'), findsOneWidget);
  });

  testWidgets('Bottom navigation switches between all 5 tabs', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // The AppBar title tracks the active tab; content assertions use
    // skipOffstage: false since PageView keeps the outgoing/incoming page
    // briefly laid out (but geometrically off-canvas) during its
    // transition animation, which the default offstage heuristic would
    // otherwise filter out even once fully settled on the new page.
    expect(find.text('Dashboard', skipOffstage: false), findsWidgets);

    await tester.tap(find.text('Execution'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Execution'), findsOneWidget);
    // The Command Bar Execution screen is the default sub-tab; switch to
    // the detailed Market Order form to check the Order Breakdown card.
    await tester.tap(find.text('Market Order'));
    await tester.pumpAndSettle();
    // Same below-the-fold situation the Positions branch below describes:
    // the Order Breakdown card sits under the tab bar, the recommendation
    // card and the symbol picker, far enough down that the sliver hasn't
    // built it on first pump. Scroll to it the way execution_tab_test.dart's
    // own scrollToOrderBreakdown helper does rather than weakening the
    // assertion -- this test is here to prove the tab really rendered.
    await tester.drag(find.byType(ListView).first, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('Order Breakdown', skipOffstage: false), findsOneWidget);

    await tester.tap(find.text('Positions'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Positions'), findsOneWidget);
    // "No open positions." is below the (now taller, with the account-wide
    // SL/TP section) Emergency Actions panel and outside the ListView's
    // lazy-build cache extent -- checked in the dedicated Positions test
    // below via dragUntilVisible instead. Here it's enough to confirm the
    // tab itself rendered.
    expect(find.text('Emergency Actions', skipOffstage: false), findsOneWidget);

    await tester.tap(find.text('Activity'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Activity'), findsOneWidget);
    // The Market Watch panel now sits above the stats/log sections, which
    // can push 'Execution Log' beyond the tab ListView's lazy-build cache
    // extent (same reason the Positions assertion above checks the panel
    // title rather than below-the-fold text) -- assert the top section
    // instead.
    expect(find.text('Market Watch', skipOffstage: false), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Settings'), findsOneWidget);
    expect(find.text('Trade Copier Broadcast', skipOffstage: false), findsOneWidget);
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
