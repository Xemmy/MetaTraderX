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

    // No accounts known yet -- the AppBar's account selector shows its
    // empty-state label, and the Dashboard's Account Hub shows its own
    // waiting message instead of any account cards.
    expect(find.text('No accounts'), findsOneWidget);
    expect(find.text('Waiting for a connected account...'), findsOneWidget);

    // The equity hero and risk rings sit between the Account Hub and the
    // per-account settings sections. With nothing connected they render
    // their placeholders rather than an empty box.
    expect(find.text('EQUITY'), findsOneWidget);
    expect(find.text('DRAWDOWN USED'), findsOneWidget);
    expect(find.text('EXPOSURE BY SYMBOL'), findsOneWidget);

    // Account Profile: auto-detected from ACCOUNT_INFO, nothing has arrived
    // yet in this test (no live socket). It now sits below the charts and
    // outside the ListView's lazy-build cache extent, so it has to be
    // scrolled to rather than found outright -- same reason the Positions
    // and Activity assertions further down scroll for their anchors.
    await tester.dragUntilVisible(
      find.text('Waiting for account...'),
      find.byType(ListView).first,
      const Offset(0, -300),
    );
    expect(find.text('Waiting for account...'), findsOneWidget);

    // Global Basket Breakeven and Auto-Strategy (the single master switch
    // for the EA's autonomous entry logic -- strategy selection itself
    // always happens on Execution) are both below the fold, Auto-Strategy
    // being the last section on the tab.
    //
    // dragUntilVisible rather than a fixed offset: the equity hero, risk
    // rings and exposure card now sit above these, and a hard-coded scroll
    // distance would have to be re-guessed every time anything is added.
    await tester.dragUntilVisible(
      find.text('Auto-Strategy'),
      find.byType(ListView).first,
      const Offset(0, -300),
    );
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

    // The empty state is below the Emergency Actions/Basket Control panels.
    // It covers pending orders as well as positions now that BASKET_STATUS
    // reports working orders -- a grid with nothing filled yet still has
    // rows to show, so "no positions" alone would be the wrong message.
    await tester.dragUntilVisible(
      find.text('No open positions or pending orders.'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    expect(find.text('No open positions or pending orders.'), findsOneWidget);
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

    // Execution is the docked centre FAB now, not a bar item -- its label
    // lives in the tooltip so the notch stays clean.
    await tester.tap(find.byTooltip('Execution'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Execution'), findsOneWidget);
    // Direction is chosen at the top of the ticket now, so the footer is a
    // single action naming the selected side rather than a BUY/SELL pair.
    // It defaults to buy, so "BUY" (disconnected placeholder text) is enough
    // to confirm the tab really rendered.
    expect(find.text('BUY', skipOffstage: false), findsOneWidget);
    expect(find.text('SELL', skipOffstage: false), findsNothing);

    await tester.tap(find.text('Positions'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Positions'), findsOneWidget);
    // The empty state is below the (now taller, with the account-wide
    // SL/TP section) Emergency Actions panel and outside the ListView's
    // lazy-build cache extent -- checked in the dedicated Positions test
    // below via dragUntilVisible instead. Here it's enough to confirm the
    // tab itself rendered.
    expect(find.text('Emergency Actions', skipOffstage: false), findsOneWidget);

    // Labelled "Analytics" in the bar; the AppBar title matches.
    await tester.tap(find.text('Analytics'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Analytics'), findsOneWidget);
    // The Market Watch panel now sits above the stats/log sections, which
    // can push 'Execution Log' beyond the tab ListView's lazy-build cache
    // extent (same reason the Positions assertion above checks the panel
    // title rather than below-the-fold text) -- assert the top section
    // instead.
    expect(find.text('Market Watch', skipOffstage: false), findsOneWidget);

    // Settings left the bar for the Assistant, and opens as a pushed route
    // from the AppBar gear -- the entry point README.md already documented.
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Settings'), findsOneWidget);
    // The search field, not a section heading. It sits OUTSIDE the tab's
    // ListView (in a Column above it), so unlike the section cards it is
    // always constructed regardless of the list's lazy-build cache extent --
    // which is what made the old 'Dashboard & Execution' anchor fragile as
    // settings were added. It is also not a tab name, so it can't collide
    // with the AppBar title or a bottom-nav label.
    expect(find.text('Search settings', skipOffstage: false), findsOneWidget);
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
