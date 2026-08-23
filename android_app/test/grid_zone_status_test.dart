import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/grid_zone_status.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/positions/screens/positions_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Emits BASKET_STATUS for one Strategy X grid plus GRID_ZONE_STATUS for its
/// Zone Exhaustion Guard state, and records what Reset Zone sends.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> resetZoneCalls = [];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendResetZone(Map<String, Object?> payloadJson, {String? accountId}) {
    resetZoneCalls.add(payloadJson);
    return true;
  }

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

  void emitGridZoneStatus(List<Object> levels) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.gridZoneStatus,
        payload: {
          'deploys': [
            {'deployId': 'grid-1', 'gridId': 4, 'levels': levels},
          ],
          'timestamp': 1735689600000,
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

Map<String, Object?> _level({required int levelId, required int rearmCount, int maxRearms = 3}) => {
      'levelId': levelId,
      'rearmCount': rearmCount,
      'maxRearms': maxRearms,
      'isExhausted': rearmCount >= maxRearms,
    };

void main() {
  group('GridZoneDeployStatus', () {
    test('exhaustedCount counts only levels flagged exhausted', () {
      final status = GridZoneDeployStatus.fromJson({
        'deployId': 'grid-1',
        'gridId': 4,
        'levels': [
          _level(levelId: 0, rearmCount: 3),
          _level(levelId: 1, rearmCount: 1),
          _level(levelId: 2, rearmCount: 3),
        ],
      });
      expect(status.exhaustedCount, 2);
      expect(status.levels, hasLength(3));
    });

    test('an empty levels list is a valid, unexhausted zone', () {
      final status = GridZoneDeployStatus.fromJson(const {'deployId': 'grid-1', 'gridId': 4, 'levels': []});
      expect(status.exhaustedCount, 0);
      expect(status.levels, isEmpty);
    });
  });

  Finder gridCardHeader() => find.textContaining('grid-1');
  Finder resetButton() => find.widgetWithText(OutlinedButton, 'Reset');
  Finder resetNaButton() => find.widgetWithText(OutlinedButton, 'Reset N/A');

  late _FakeWebSocketService fakeService;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fakeService = _FakeWebSocketService();
  });

  tearDown(() async {
    await fakeService.disposeFake();
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fakeService)],
        child: const MaterialApp(home: Scaffold(body: PositionsTab())),
      ),
    );
    await tester.pumpAndSettle();
    fakeService.emitBasket(
      positions: const [
        {
          'ticket': 1001,
          'orderId': 'grid-1',
          'tranche': 'Grid-L0',
          'symbol': 'EURUSD',
          'floatingPnl': 0.0,
          'swap': 0.0,
          'commission': 0.0,
          'direction': 'BUY',
          'volume': 0.10,
          'openPrice': 1.2000,
          'sl': 1.1900,
        },
      ],
      pendingOrders: const [],
    );
    await tester.pumpAndSettle();
  }

  Future<void> expandGridControls(WidgetTester tester) async {
    await tester.tap(gridCardHeader());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grid Controls'));
    await tester.pumpAndSettle();
  }

  group('Reset Zone gating (Zone Exhaustion Guard state on the wire)', () {
    testWidgets('is disabled and relabelled before any GRID_ZONE_STATUS has arrived', (tester) async {
      await pump(tester);
      await expandGridControls(tester);

      expect(resetNaButton(), findsOneWidget);
      expect(resetButton(), findsNothing);
      final button = tester.widget<OutlinedButton>(resetNaButton());
      expect(button.onPressed, isNull);
    });

    testWidgets('is disabled and relabelled when nothing is exhausted', (tester) async {
      await pump(tester);
      fakeService.emitGridZoneStatus([
        _level(levelId: 0, rearmCount: 1),
        _level(levelId: 1, rearmCount: 0),
      ]);
      await tester.pumpAndSettle();
      await expandGridControls(tester);

      expect(resetNaButton(), findsOneWidget);
      expect(find.textContaining('0 of 2 level(s) exhausted'), findsOneWidget);
    });

    testWidgets('is enabled once a level is exhausted, and the summary says how many', (tester) async {
      await pump(tester);
      fakeService.emitGridZoneStatus([
        _level(levelId: 0, rearmCount: 3), // exhausted
        _level(levelId: 1, rearmCount: 3), // exhausted
        _level(levelId: 2, rearmCount: 1),
      ]);
      await tester.pumpAndSettle();
      await expandGridControls(tester);

      expect(resetButton(), findsOneWidget);
      expect(resetNaButton(), findsNothing);
      final button = tester.widget<OutlinedButton>(resetButton());
      expect(button.onPressed, isNotNull);
      expect(find.textContaining('2 of 3 level(s) exhausted'), findsOneWidget);
    });

    testWidgets('confirming Reset sends the grid\'s orderId', (tester) async {
      await pump(tester);
      fakeService.emitGridZoneStatus([_level(levelId: 0, rearmCount: 3)]);
      await tester.pumpAndSettle();
      await expandGridControls(tester);

      await tester.tap(resetButton());
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
      await tester.pumpAndSettle();

      expect(fakeService.resetZoneCalls.single, {'orderId': 'grid-1'});
    });
  });
}
