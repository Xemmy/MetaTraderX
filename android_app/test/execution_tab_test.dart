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
    expect(find.text('SL:'), findsOneWidget);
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

  testWidgets('SL and TP are always-visible price rows; Comment sits under Advanced', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.text('SL:'), findsOneWidget);
    expect(find.text('TP:'), findsOneWidget);
    expect(find.text('Risk:'), findsOneWidget);
    expect(find.text('Comment (optional)'), findsNothing);

    await tester.ensureVisible(find.text('Advanced'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();

    expect(find.text('Comment (optional)'), findsOneWidget);
  });

  testWidgets('the ticket shows no pips UI', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.textContaining('pips'), findsNothing);
    expect(find.text('10 pips'), findsNothing);
  });

  testWidgets('style chips are Scalp / Day / Swing / Custom', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    for (final key in ['scalper', 'intraday', 'position', 'custom']) {
      expect(find.byKey(ValueKey('style-$key')), findsOneWidget);
    }
    expect(find.text('Trade style'), findsNothing);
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
    expect(find.text('SL:'), findsNothing, reason: 'the manual ticket should be gone');

    await tester.tap(find.text('VWAP Fade'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Manual'));
    await tester.pumpAndSettle();
    expect(find.text('SL:'), findsOneWidget);
  });

  testWidgets('no routine Drawdown Left badge or refresh icon -- only kill-switch warnings', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // Nothing is wrong (no snapshot, no ladder), so the top row is empty.
    expect(find.textContaining('Drawdown Left'), findsNothing);
    expect(find.byTooltip('Re-analyze market'), findsNothing);
    expect(find.byKey(const Key('killSwitchOff')), findsNothing);
    expect(find.byKey(const Key('killSwitchPausedByLadder')), findsNothing);
  });

  testWidgets('the submit button stays disabled with no connection', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    final submit = tester.widget<FilledButton>(
      find.ancestor(of: find.text('BUY'), matching: find.byType(FilledButton)),
    );
    expect(submit.onPressed, isNull);
  });

  testWidgets('SL is one price box with no Pips/Price unit dropdown', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.text('SL (Pips)'), findsNothing);
    expect(find.text('SL (Price)'), findsNothing);
    expect(find.byKey(const ValueKey('SL-unit')), findsNothing);
  });

  testWidgets('symbol field opens the searchable picker', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-field')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('symbol-picker-search')), findsOneWidget);
  });

  testWidgets('there is one way to choose a symbol: the picker, favorites first', (tester) async {
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    // No second row of pair chips on the ticket itself.
    expect(find.byKey(const ValueKey('quick-pair-EURUSD')), findsNothing);
    expect(find.byKey(const ValueKey('favourite-EURUSD')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('symbol-field')));
    await tester.pumpAndSettle();

    // Favorites lead; the long list and its category chips stay hidden.
    expect(find.byKey(const ValueKey('favourite-EURUSD')), findsOneWidget);
    expect(find.byKey(const ValueKey('favourite-XAUUSD')), findsOneWidget);
    expect(find.byKey(const ValueKey('symbol-category-fxMajors')), findsNothing);
    expect(find.byKey(const ValueKey('symbol-browse-all')), findsOneWidget);
  });

  testWidgets('Style row states what the style does and opens an editor', (tester) async {
    tester.view.physicalSize = const Size(412, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('style-caption')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('style-intraday')));
    await tester.pumpAndSettle();
    expect(find.text('Day: risk 1% - TP = 2x your SL'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('style-edit')));
    await tester.pumpAndSettle();
    expect(find.text('Trade styles'), findsOneWidget);

    // Editing Day on the sub-screen updates the ticket when it returns.
    await tester.enterText(find.byKey(const ValueKey('style-ratio-intraday')), '3');
    await tester.tap(find.byKey(const ValueKey('styles-save')));
    await tester.pumpAndSettle();
    expect(find.text('Day: risk 1% - TP = 3x your SL'), findsOneWidget);
  });

  testWidgets('Stop Loss and the submit button fit on a phone screen without scrolling', (tester) async {
    tester.view.physicalSize = const Size(412, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(appWithFakeSocket());
    await tester.pumpAndSettle();

    final screen = tester.getRect(find.byType(Scaffold).first);
    expect(screen.contains(tester.getCenter(find.text('SL:'))), isTrue);
    expect(screen.contains(tester.getCenter(find.byType(FilledButton).last)), isTrue);
    expect(tester.takeException(), isNull);
  });
}
