import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/positions/screens/positions_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Emits one BASKET_STATUS carrying a single grid leg, so the Positions tab
/// has a real grid group to render Grid Controls for, and records what the
/// Let-it-run switch actually sends.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> runModeCalls = [];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendSetGridRunMode(Map<String, Object?> payloadJson, {String? accountId}) {
    runModeCalls.add(payloadJson);
    return true;
  }

  void emitGridLeg() {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: const {
          'totalFloatingPnl': 7.5,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': [
            {
              'ticket': 1001,
              'orderId': 'grid-1',
              'tranche': 'Grid-L1',
              'symbol': 'XAUUSD',
              'floatingPnl': 7.5,
              'swap': 0.0,
              'commission': 0.0,
              'direction': 'BUY',
              'volume': 0.01,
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
  late _FakeWebSocketService fakeService;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fakeService = _FakeWebSocketService();
  });

  tearDown(() async {
    await fakeService.disposeFake();
  });

  Future<void> pumpWithGrid(WidgetTester tester) async {
    // Taller than the 800x600 default so the expanded panel's controls are
    // all laid out and tappable without scrolling the list first.
    await tester.binding.setSurfaceSize(const Size(1000, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fakeService)],
        child: const MaterialApp(home: Scaffold(body: PositionsTab())),
      ),
    );
    await tester.pumpAndSettle();
    fakeService.emitGridLeg();
    await tester.pumpAndSettle();

    // Grid Controls is a collapsed-by-default panel; open the group card and
    // then the panel to reach the switch. Exact match on the card's own
    // "$symbol · $groupKey" header -- a plain "XAUUSD" also appears in the
    // new exposure strip above it, so a substring finder would be ambiguous.
    await tester.tap(find.text('XAUUSD · grid-1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grid Controls'));
    await tester.pumpAndSettle();
  }

  testWidgets('Let it run asks before suspending the give-back lock', (tester) async {
    await pumpWithGrid(tester);

    expect(find.text('Let it run'), findsOneWidget);
    await tester.tap(find.text('Let it run'));
    await tester.pumpAndSettle();

    // Nothing goes to the EA until the dialog is confirmed.
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Let this grid run?'), findsOneWidget);
    expect(fakeService.runModeCalls, isEmpty);
  });

  testWidgets('cancelling leaves the grid exactly as it was', (tester) async {
    await pumpWithGrid(tester);

    await tester.tap(find.text('Let it run'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(fakeService.runModeCalls, isEmpty);
  });

  testWidgets('confirming suspends the give-back lock WITHOUT arming the trail, for this grid only',
      (tester) async {
    await pumpWithGrid(tester);

    await tester.tap(find.text('Let it run'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Let it run'));
    await tester.pumpAndSettle();

    // SET_GRID_RUN_MODE always carries both flags, so this passes the trail's
    // CURRENT state through unchanged -- off, since nothing armed it.
    //
    // This used to send `trailingStop: true`, arming the Chandelier ATR trail
    // as a side effect of suspending the give-back lock. That meant a trader
    // who wanted the cycle to run to target also, invisibly, got their grid's
    // stops re-priced every few seconds, with nothing in the UI saying so and
    // no way to turn it back off. The two are separate switches now.
    expect(fakeService.runModeCalls.single, {
      'orderId': 'grid-1',
      'giveBackEnabled': false,
      'trailingStop': false,
    });
  });

  testWidgets('the trailing stop is its own switch, and arming it leaves the give-back lock alone',
      (tester) async {
    await pumpWithGrid(tester);

    expect(find.text('Trailing stop'), findsOneWidget);
    await tester.tap(find.text('Trailing stop'));
    await tester.pumpAndSettle();

    // Same confirm-first stance as Let it run: nothing reaches the EA until
    // the dialog is accepted.
    expect(find.text('Arm the trailing stop?'), findsOneWidget);
    expect(fakeService.runModeCalls, isEmpty);

    await tester.tap(find.widgetWithText(FilledButton, 'Arm trail'));
    await tester.pumpAndSettle();

    expect(fakeService.runModeCalls.single, {
      'orderId': 'grid-1',
      // Give-back lock untouched: the trail switch carries its current value
      // through, and nothing suspended it.
      'giveBackEnabled': true,
      'trailingStop': true,
    });
  });
}
