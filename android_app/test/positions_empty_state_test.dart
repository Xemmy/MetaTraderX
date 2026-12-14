import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/main/state/selected_tab_provider.dart';
import 'package:android_app/features/positions/screens/positions_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void emitEmptyBasket() => _msgs.add(
        BridgeBroadcastMessage(
          type: MessageType.basketStatus,
          payload: {
            'totalFloatingPnl': 0.0,
            'breakevenEnabled': false,
            'breakevenLocked': false,
            'timestamp': 1735689600000,
            'positions': const [],
            'pendingOrders': const [],
          },
          timestamp: 1735689600000,
        ),
      );

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  late _FakeWebSocketService fake;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
    container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
  });

  tearDown(() async {
    await fake.disposeFake();
  });

  /// The dashboard notifier owns timers (stale-data checks), so the
  /// container must be disposed inside the test body, before flutter_test
  /// checks for pending timers.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  }

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: PositionsTab())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('before the EA reports, Positions says so and does not claim the account is flat', (tester) async {
    await pump(tester);

    expect(find.text(kPositionsNotReportedText), findsOneWidget);
    expect(find.text('No open positions or pending orders.'), findsNothing);
    expect(find.byKey(const ValueKey('positions-empty-open-trade')), findsNothing,
        reason: 'no "first trade" invitation while the real state is unknown');

    await finish(tester);
  });

  testWidgets('a known-empty Positions tab is not a dead end: Open a trade goes to Execution', (tester) async {
    await pump(tester);
    fake.emitEmptyBasket();
    await tester.pumpAndSettle();

    expect(find.text('No open positions or pending orders.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('positions-empty-open-trade')));
    await tester.pump();
    expect(container.read(selectedTabProvider), kExecutionTabIndex);

    await finish(tester);
  });
}
