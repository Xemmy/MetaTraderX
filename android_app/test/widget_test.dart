import 'package:android_app/app.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/settings_providers.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/main/state/selected_tab_provider.dart';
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
    // empty-state label, and the Dashboard stands down to a single waiting
    // card in place of every block that would otherwise be a screen of
    // dashes. The equity hero, risk ring, exposure and Automation sections
    // are therefore all deliberately absent here; `dashboard_tab_test.dart`
    // covers them with accounts actually present.
    expect(find.text('No accounts'), findsOneWidget);
    expect(find.text('Waiting for a connected account...'), findsOneWidget);
    expect(find.text('EQUITY'), findsNothing);
  });

  testWidgets('Positions tab starts with the essentials, and Emergency / Basket can be added from Customize', (
    tester,
  ) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Positions'));
    await tester.pumpAndSettle();

    // Not on screen out of the box -- PANIC stays in the AppBar regardless.
    expect(find.text('Emergency'), findsNothing);
    expect(find.text('Basket'), findsNothing);
    expect(find.byTooltip('PANIC: Close All Positions'), findsOneWidget);

    // Add Basket back through the Customize sheet.
    await tester.tap(find.byKey(const ValueKey('customize-screen')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('layout-add-basket')),
      200,
      scrollable: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first,
    );
    await tester.tap(find.byKey(const ValueKey('layout-add-basket')));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byKey(const ValueKey('layout-add-emergency')))).pop();
    await tester.pumpAndSettle();

    // Collapsed by default to prevent accidental triggers.
    expect(find.text('Basket'), findsOneWidget);
    expect(find.text('Cancel Pendings'), findsNothing);
    await tester.tap(find.text('Basket'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel Pendings'), findsOneWidget);

    // Never connected, so the EA has not reported: the list says so rather
    // than claiming the account is flat (unknown is not zero). The known-
    // empty state is covered by grid_pending_edit_test.dart.
    await tester.dragUntilVisible(
      find.text('The EA has not reported its positions yet.'),
      // positions_tab.dart scrolls via CustomScrollView + slivers, not a
      // plain ListView -- see that file's own doc comment on why.
      find.byType(CustomScrollView),
      const Offset(0, -300),
    );
    expect(find.text('The EA has not reported its positions yet.'), findsOneWidget);
    expect(find.text('No open positions or pending orders.'), findsNothing);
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
    // Here it's enough to confirm the tab itself rendered.
    expect(find.text('The EA has not reported its positions yet.', skipOffstage: false), findsOneWidget);

    // Labelled "Analytics" in the bar; the AppBar title matches.
    await tester.tap(find.text('Analytics'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Analytics'), findsOneWidget);
    // docs/ANALYTICS_PROGRESSIVE_DISCLOSURE_PLAN.md: every section is a
    // collapsed CollapsibleSectionCard on first build, so 'Market Watch' is
    // now the top section's header text rather than a heading above an
    // always-expanded panel -- still enough to confirm the tab rendered,
    // same reason the Positions assertion above checks a panel title rather
    // than below-the-fold text.
    expect(find.text('Market Watch', skipOffstage: false), findsOneWidget);

    // Market always fills the fifth slot; the floating Ask AI chip only
    // appears once enabled in Settings (showAssistant defaults off).
    expect(find.text('Assistant', skipOffstage: false), findsNothing);
    expect(find.byKey(const ValueKey('ask-ai-chip')), findsNothing);
    // No app-bar button for Market any more: it is reached by swiping past
    // the last bottom-bar tab (or by selecting its tab index).
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first))
        .read(selectedTabProvider.notifier)
        .state = kMarketTabIndex;
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Market'), findsOneWidget);
    expect(find.text('Charts', skipOffstage: false), findsOneWidget);

    // Settings takes the fifth bottom-bar slot and opens as a pushed route.
    await tester.tap(find.text('Settings'));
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
      ProviderScope(overrides: [settingsProvider.overrideWith((ref) async => null)], child: const MetaTraderXApp()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SetupScreen), findsOneWidget);
    expect(find.text('Connect to your bridge'), findsOneWidget);
  });
}
