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

/// Emits BASKET_STATUS frames carrying a grid's resting legs (and optionally
/// its filled ones), and records what the Edit-grid sheet sends.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> modifyGridCalls = [];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendModifyGrid(Map<String, Object?> payloadJson, {String? accountId}) {
    modifyGridCalls.add(payloadJson);
    return true;
  }

  // Swallow the symbol subscription the sheet fires on open.
  @override
  bool sendSubscribeSymbols(List<String> symbols, {String? accountId}) => true;

  void emitBasket({required List<Object> positions, required List<Object> pendingOrders}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          'totalFloatingPnl': 0.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': positions,
          'pendingOrders': pendingOrders,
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

Map<String, Object?> _position({required int ticket, required String tranche, double openPrice = 1.2000}) => {
      'ticket': ticket,
      'orderId': 'grid-1',
      'tranche': tranche,
      'symbol': 'EURUSD',
      'floatingPnl': 0.0,
      'swap': 0.0,
      'commission': 0.0,
      'direction': 'BUY',
      'volume': 0.10,
      'openPrice': openPrice,
      'sl': 1.1900,
    };

Map<String, Object?> _pending({
  required int ticket,
  required int level,
  required double price,
}) =>
    {
      'ticket': ticket,
      'orderId': 'grid-1',
      'tranche': 'Grid-L$level',
      'symbol': 'EURUSD',
      'type': 'BUY_LIMIT',
      'direction': 'BUY',
      'volume': 0.10,
      'price': price,
      'sl': 1.1900,
      'tp': 0,
      'gridId': 4,
      'level': level,
      'typeTime': 'GTC',
      'expiry': 0,
    };

void main() {
  /// The grid card's own header, "EURUSD · grid-1".
  ///
  /// Deliberately not `find.textContaining('EURUSD')`: the Positions tab now
  /// also renders a per-pair average-entry panel above the cards, which prints
  /// the same symbol. Matching the deployId as well as the symbol keeps this
  /// pointed at the card these tests are actually driving.
  Finder gridCardHeader() => find.textContaining('grid-1');


  late _FakeWebSocketService fakeService;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fakeService = _FakeWebSocketService();
  });

  tearDown(() async {
    await fakeService.disposeFake();
  });

  Future<void> pump(
    WidgetTester tester, {
    required List<Object> positions,
    required List<Object> pendingOrders,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fakeService)],
        child: const MaterialApp(home: Scaffold(body: PositionsTab())),
      ),
    );
    await tester.pumpAndSettle();
    fakeService.emitBasket(positions: positions, pendingOrders: pendingOrders);
    await tester.pumpAndSettle();
  }

  testWidgets('a grid with nothing filled still gets a card', (tester) async {
    // The case that was completely invisible before: no positions at all, so
    // the old grouping (over positions only) produced no card, and the EA
    // suppressed the broadcast entirely.
    await pump(tester, positions: const [], pendingOrders: [
      _pending(ticket: 2001, level: 0, price: 1.1960),
      _pending(ticket: 2002, level: 1, price: 1.1940),
    ]);

    expect(find.text('No open positions or pending orders.'), findsNothing);
    expect(gridCardHeader(), findsOneWidget);
    expect(find.text('2 pending'), findsOneWidget);
  });

  testWidgets('open and resting legs of one grid share a single card', (tester) async {
    await pump(
      tester,
      positions: [_position(ticket: 1001, tranche: 'Grid-L0')],
      pendingOrders: [
        _pending(ticket: 2001, level: 1, price: 1.1960),
        _pending(ticket: 2002, level: 2, price: 1.1940),
      ],
    );

    expect(find.text('1 tranche(s) open · 2 pending'), findsOneWidget);

    await tester.tap(gridCardHeader());
    await tester.pumpAndSettle();

    // Both row types render, under the resting-orders divider.
    expect(find.text('Resting orders'), findsOneWidget);
    expect(find.textContaining('#2001'), findsOneWidget);
    expect(find.textContaining('#2002'), findsOneWidget);
    expect(find.textContaining('Entry 1.19600'), findsOneWidget);
  });

  testWidgets('the empty state covers pending orders too', (tester) async {
    await pump(tester, positions: const [], pendingOrders: const []);
    expect(find.text('No open positions or pending orders.'), findsOneWidget);
  });

  testWidgets('Edit grid sends the new shared stop for the whole ladder', (tester) async {
    await pump(
      tester,
      positions: [_position(ticket: 1001, tranche: 'Grid-L0')],
      pendingOrders: [_pending(ticket: 2001, level: 1, price: 1.1960)],
    );

    await tester.tap(gridCardHeader());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grid Controls'));
    await tester.pumpAndSettle();

    expect(find.text('Edit grid'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Edit'));
    await tester.pumpAndSettle();

    // The sheet spells out that the stop reaches the filled leg as well.
    expect(find.textContaining('1 open · 1 resting'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Outer stop loss (price, shared by every leg)'),
      '1.1850',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Review'));
    await tester.pumpAndSettle();

    // Nothing is sent until the confirm dialog is accepted.
    expect(fakeService.modifyGridCalls, isEmpty);
    expect(find.textContaining('changes the risk on all 2'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
    await tester.pumpAndSettle();

    expect(fakeService.modifyGridCalls.single, {'orderId': 'grid-1', 'outerSL': 1.1850});
  });

  testWidgets('a wrong-side stop is refused locally and sends nothing', (tester) async {
    await pump(
      tester,
      positions: [_position(ticket: 1001, tranche: 'Grid-L0')],
      pendingOrders: [_pending(ticket: 2001, level: 1, price: 1.1960)],
    );

    await tester.tap(gridCardHeader());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grid Controls'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Edit'));
    await tester.pumpAndSettle();

    // Above the lowest leg on a BUY ladder -- a stop there would be on the
    // wrong side of part of the grid, which the EA would reject anyway.
    await tester.enterText(
      find.widgetWithText(TextField, 'Outer stop loss (price, shared by every leg)'),
      '1.2500',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Review'));
    await tester.pumpAndSettle();

    expect(find.textContaining('must be below the entire range'), findsOneWidget);
    expect(fakeService.modifyGridCalls, isEmpty);
  });

  testWidgets('resizing a resting leg sends it addressed by level', (tester) async {
    await pump(
      tester,
      positions: const [],
      pendingOrders: [_pending(ticket: 2001, level: 1, price: 1.1960)],
    );

    await tester.tap(gridCardHeader());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grid Controls'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Edit'));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Lots'), '0.25');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
    await tester.pumpAndSettle();

    expect(fakeService.modifyGridCalls.single, {
      'orderId': 'grid-1',
      'legVolumes': [
        {'level': 1, 'volume': 0.25},
      ],
    });
  });

  testWidgets('an untouched sheet refuses to send a no-op', (tester) async {
    await pump(
      tester,
      positions: const [],
      pendingOrders: [_pending(ticket: 2001, level: 1, price: 1.1960)],
    );

    await tester.tap(gridCardHeader());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grid Controls'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Edit'));
    await tester.pumpAndSettle();

    // Stop prefilled from the legs, volumes prefilled from each leg -- so
    // pressing Review without editing anything must not send a command.
    await tester.tap(find.widgetWithText(FilledButton, 'Review'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Nothing to change'), findsOneWidget);
    expect(fakeService.modifyGridCalls, isEmpty);
  });

  testWidgets('widening the spacing moves resting legs, anchored on the one nearest price', (tester) async {
    // BUY grid, stop 1.1900 (fixture default), resting at 1.1960/1.1940:
    // step 0.002. Widen 25% -> 0.0025, anchor 1.1960 stays, 1.1940 -> 1.1935.
    await pump(
      tester,
      positions: const [],
      pendingOrders: [
        _pending(ticket: 2001, level: 1, price: 1.1960),
        _pending(ticket: 2002, level: 2, price: 1.1940),
      ],
    );

    await tester.tap(gridCardHeader());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grid Controls'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Edit'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ActionChip, 'Wider 25%'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Review'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Moves 1 resting leg(s)'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
    await tester.pumpAndSettle();

    final call = fakeService.modifyGridCalls.single;
    expect(call['orderId'], 'grid-1');
    final moved = call['legPrices']! as List;
    expect(moved, hasLength(1));
    expect((moved.single as Map)['level'], 2);
    expect((moved.single as Map)['price'] as double, closeTo(1.1935, 1e-9));
  });

  testWidgets('a leg moved past the stop is refused locally', (tester) async {
    await pump(
      tester,
      positions: const [],
      pendingOrders: [
        _pending(ticket: 2001, level: 1, price: 1.1960),
        _pending(ticket: 2002, level: 2, price: 1.1940),
      ],
    );

    await tester.tap(gridCardHeader());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grid Controls'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Edit'));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Step between legs'), '0.02');
    await tester.tap(find.widgetWithText(FilledButton, 'Set'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Review'));
    await tester.pumpAndSettle();

    expect(find.textContaining('past the stop'), findsOneWidget);
    expect(fakeService.modifyGridCalls, isEmpty);
  });
}
