import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/accounts_block.dart';
import 'package:android_app/features/main/screens/main_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The AppBar's PANIC button sends NUKE_ALL -- cancel every pending order and
/// force-close every position the EA owns. It sits on all five tabs beside the
/// account dropdown, so a mis-tap is entirely possible, and it used to fire on
/// a single tap with no confirmation at all.
///
/// These tests pin the two halves that matter: nothing reaches the EA before
/// confirming, and the dialog says what "everything" currently means.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  int nukeAllCount = 0;

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendNukeAll({String? accountId}) {
    nukeAllCount++;
    return true;
  }

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  /// [managed] EA-owned positions at -70.00 each, [unmanaged] hand-opened ones
  /// (magic 0) that NUKE_ALL cannot reach, and [pendings] resting orders.
  void emitBasket({int managed = 0, int unmanaged = 0, int pendings = 0, String? scope, double? scopePnl}) {
    final positions = <Map<String, dynamic>>[
      for (var i = 0; i < managed; i++)
        {
          'ticket': 100 + i,
          'orderId': 'o-$i',
          'tranche': 'A-Scalp',
          'symbol': 'XAUUSD',
          'floatingPnl': -70.0,
          'swap': 0.0,
          'commission': 0.0,
          'isManaged': true,
        },
      for (var i = 0; i < unmanaged; i++)
        {
          'ticket': 900 + i,
          'orderId': '',
          'tranche': 'Manual',
          'symbol': 'EURUSD',
          'floatingPnl': -500.0,
          'swap': 0.0,
          'commission': 0.0,
          'isManaged': false,
          'magic': 0,
        },
    ];
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          // EA-owned only, deliberately -- the same figure the dialog quotes.
          'totalFloatingPnl': -70.0 * managed,
          if (scope != null) 'basketScope': scope,
          if (scopePnl != null) 'basketScopeFloatingPnl': scopePnl,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': positions,
          'pendingOrders': [
            for (var i = 0; i < pendings; i++)
              {
                'ticket': 500 + i,
                'orderId': 'p-$i',
                'tranche': 'B-Runner',
                'symbol': 'XAUUSD',
                'type': 'BUY_LIMIT',
                'volume': 0.10,
                'price': 2000.0,
              },
          ],
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  late _FakeWebSocketService fake;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
  });

  tearDown(() async => fake.disposeFake());

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: MainScreen()),
      ),
    );
    await tester.pumpAndSettle();
    fake.connect_();
  }

  Finder panicButton() => find.byTooltip('PANIC: Close All Positions');

  /// Scoped to the dialog on purpose: the Dashboard behind it also prints the
  /// basket P&L, so a bare `find.textContaining('-140.00')` matches the page
  /// underneath and proves nothing about what the trader is being asked.
  Finder inDialog(String text) => find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining(text),
      );

  testWidgets('hidden on the Execution tab only, along with the account chip', (tester) async {
    await pump(tester);
    expect(panicButton(), findsOneWidget);
    expect(find.byType(AccountSwitcherButton), findsOneWidget);

    await tester.tap(find.byTooltip('Execution'));
    await tester.pumpAndSettle();
    expect(panicButton(), findsNothing);
    expect(find.byType(AccountSwitcherButton), findsNothing);

    await tester.tap(find.text('Positions'));
    await tester.pumpAndSettle();
    expect(panicButton(), findsOneWidget);
    expect(find.byType(AccountSwitcherButton), findsOneWidget);
  });

  testWidgets('a tap opens a confirmation and sends nothing', (tester) async {
    await pump(tester);
    fake.emitBasket(managed: 3, pendings: 4);
    await tester.pumpAndSettle();

    await tester.tap(panicButton());
    await tester.pumpAndSettle();

    expect(find.text('Close everything?'), findsOneWidget);
    expect(fake.nukeAllCount, 0, reason: 'nothing may reach the EA before confirming');
  });

  testWidgets('the dialog names what is actually about to close', (tester) async {
    // A generic "are you sure?" is what this replaced. The counts and the
    // money are already in hand from BASKET_STATUS, so the trader can read
    // what "everything" means before agreeing to it.
    await pump(tester);
    fake.emitBasket(managed: 3, pendings: 4);
    await tester.pumpAndSettle();

    await tester.tap(panicButton());
    await tester.pumpAndSettle();

    expect(inDialog('cancels 4 pending orders'), findsOneWidget);
    expect(inDialog('force-closes 3 open positions'), findsOneWidget);
    expect(inDialog('-210.00'), findsOneWidget);
  });

  testWidgets('confirming fires NUKE_ALL exactly once', (tester) async {
    await pump(tester);
    fake.emitBasket(managed: 1, pendings: 1);
    await tester.pumpAndSettle();

    await tester.tap(panicButton());
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Close everything'));
    await tester.pumpAndSettle();

    expect(fake.nukeAllCount, 1);
  });

  testWidgets('cancelling fires nothing', (tester) async {
    await pump(tester);
    fake.emitBasket(managed: 2, pendings: 0);
    await tester.pumpAndSettle();

    await tester.tap(panicButton());
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(fake.nukeAllCount, 0);
  });

  testWidgets('hand-opened positions are excluded from the count and called out', (tester) async {
    // NUKE_ALL only reaches positions the EA owns -- every EA write path keeps
    // its own IsOurMagic filter. Counting the manual one would overstate the
    // blast radius, and its -500 would make the quoted P&L a fiction.
    await pump(tester);
    fake.emitBasket(managed: 2, unmanaged: 1, pendings: 0);
    await tester.pumpAndSettle();

    await tester.tap(panicButton());
    await tester.pumpAndSettle();

    expect(inDialog('force-closes 2 open positions'), findsOneWidget);
    expect(inDialog('-140.00'), findsOneWidget);
    expect(inDialog('1 hand-opened position is not touched'), findsOneWidget);
  });

  testWidgets('a widened Basket Command Scope counts hand-opened positions and never says "not touched"', (tester) async {
    // NUKE_ALL follows IsCommandableMagic: at EA_MANUAL the hand-opened trade
    // closes too, so the dialog must count it and quote the scope's P&L.
    await pump(tester);
    fake.emitBasket(managed: 2, unmanaged: 1, pendings: 0, scope: 'EA_MANUAL', scopePnl: -640.0);
    await tester.pumpAndSettle();

    await tester.tap(panicButton());
    await tester.pumpAndSettle();

    expect(inDialog('force-closes 3 open positions'), findsOneWidget);
    expect(inDialog('plus your hand-opened trades'), findsOneWidget);
    expect(inDialog('-640.00'), findsOneWidget);
    expect(inDialog('includes 1 hand-opened position'), findsOneWidget);
    expect(inDialog('not touched'), findsNothing);
  });

  testWidgets('stays fireable when the last reading says nothing is open', (tester) async {
    // The button must NOT disable itself on a stale zero. A panic button that
    // refuses because its last update said "nothing here" is exactly the
    // failure it exists to prevent.
    await pump(tester);
    fake.emitBasket();
    await tester.pumpAndSettle();

    await tester.tap(panicButton());
    await tester.pumpAndSettle();

    expect(inDialog('last reported nothing open'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Close everything'));
    await tester.pumpAndSettle();
    expect(fake.nukeAllCount, 1);
  });

  testWidgets('says so rather than inventing counts before the first BASKET_STATUS', (tester) async {
    await pump(tester);
    await tester.pumpAndSettle();

    await tester.tap(panicButton());
    await tester.pumpAndSettle();

    expect(inDialog('has not reported its positions yet'), findsOneWidget);
  });
}
