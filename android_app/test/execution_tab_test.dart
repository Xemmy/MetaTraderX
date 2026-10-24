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

  testWidgets('leads with the deploy-mode selector, defaulting to the manual ticket', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // The old TabBar (Command Bar / Market Order / Strategy X Grid /
    // Scalping) and its "Analyzing market conditions" card are both gone.
    expect(find.text('Market Order'), findsNothing);
    expect(find.text('Analyzing market conditions'), findsNothing);

    // Strategy selection is now the first decision on the screen rather than
    // two buttons buried in a collapsed Advanced panel. Both strategy flags
    // default on, so all three modes are offered.
    expect(find.text('Manual'), findsOneWidget);
    expect(find.text('Grid'), findsOneWidget);
    expect(find.text('VWAP Fade'), findsOneWidget);

    // Manual is selected by default, so the ticket renders.
    expect(find.text('Trade style'), findsOneWidget);
  });

  testWidgets('direction is chosen before the ticket, and the action states it', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // Buy/Sell is a selector at the top, not two competing buttons at the
    // bottom. The footer is a single action naming the chosen direction.
    expect(find.text('Buy'), findsOneWidget);
    expect(find.text('Sell'), findsOneWidget);

    // Defaults to buy -- what the old price-inference already assumed -- so
    // an untouched ticket behaves as it always did.
    expect(find.text('BUY'), findsOneWidget);
    expect(find.text('SELL'), findsNothing);

    await tester.tap(find.text('Sell'));
    await tester.pumpAndSettle();

    expect(find.text('SELL'), findsOneWidget);
    expect(find.text('BUY'), findsNothing);
  });

  testWidgets('Take Profit is under Advanced; Stop Loss is not', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // A stop is required -- the bridge and the EA both reject an order
    // without one -- so it stays visible. A target is optional.
    expect(find.text('Stop Loss'), findsOneWidget);
    expect(find.text('Take Profit'), findsNothing);

    // The panel sits below the fold on a 800x600 test surface.
    await tester.ensureVisible(find.text('Advanced'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();

    expect(find.text('Take Profit'), findsOneWidget);
  });

  testWidgets('the Advanced panel no longer hides a second way to open a position', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Advanced'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();

    // These two buttons used to live here, each opening a full-height deploy
    // sheet -- an entire second execution path, two taps deep, under a
    // heading that gave no hint of it. They are the top-level selector now.
    expect(find.text('Strategy X Grid'), findsNothing);
    expect(find.text('Scalping (VWAP)'), findsNothing);
  });

  testWidgets('switching modes swaps the body in place, without overflowing', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // Both forms were previously only ever rendered inside a
    // FractionallySizedBox sheet at 92% of screen height. They now live in an
    // Expanded on the tab itself, so this pins that they lay out there --
    // pumpAndSettle throws on a RenderFlex overflow, which is the specific
    // regression a sheet-to-inline move risks.
    await tester.tap(find.text('Grid'));
    await tester.pumpAndSettle();
    expect(find.text('Trade style'), findsNothing, reason: 'the manual ticket should be gone');

    await tester.tap(find.text('VWAP Fade'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Manual'));
    await tester.pumpAndSettle();
    expect(find.text('Trade style'), findsOneWidget);
  });

  testWidgets('shows the Drawdown Left badge instead of the recommendation card', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // No REGIME_SNAPSHOT reply ever arrives without a live socket, so the
    // badge renders its waiting state rather than crashing.
    expect(find.textContaining('Drawdown Left'), findsOneWidget);
  });

  testWidgets('the submit button stays disabled with no connection', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    final submit = tester.widget<FilledButton>(
      find.ancestor(of: find.text('BUY'), matching: find.byType(FilledButton)),
    );
    expect(submit.onPressed, isNull);
  });

  testWidgets('SL is a single box with no Pips/Price unit dropdown', (tester) async {
    // Price-first like the Grid form: no stacked boxes, no unit picker.
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.text('SL (Pips)'), findsNothing);
    expect(find.text('SL (Price)'), findsNothing);
    expect(find.text('TP (Pips)'), findsNothing);
    expect(find.text('TP (Price)'), findsNothing);
    expect(find.byKey(const ValueKey('SL-unit')), findsNothing);
  });

  testWidgets('falls back to a pips box while the symbol has no live price', (tester) async {
    // No socket here, so no tick and no symbol info: there is nothing to
    // convert a pip distance into, so the box types pips directly.
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.text('SL (pips)'), findsOneWidget);
    expect(find.text('SL (price)'), findsNothing);
  });

  testWidgets('symbol field opens the searchable picker', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-field')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('symbol-picker-search')), findsOneWidget);
  });

  testWidgets('quick-pair chips render from the watchlist', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('quick-pair-EURUSD')), findsOneWidget);
    expect(find.byKey(const ValueKey('quick-pair-XAUUSD')), findsOneWidget);
  });

  testWidgets('Stop Loss and the submit button fit on a phone screen without scrolling', (tester) async {
    tester.view.physicalSize = const Size(412, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    final screen = tester.getRect(find.byType(Scaffold).first);
    expect(screen.contains(tester.getCenter(find.text('Stop Loss'))), isTrue);
    expect(screen.contains(tester.getCenter(find.byType(FilledButton).last)), isTrue);
    expect(tester.takeException(), isNull);
  });
}
