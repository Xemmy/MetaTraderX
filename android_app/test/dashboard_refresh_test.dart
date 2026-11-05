import 'dart:async';

import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/screens/dashboard_tab.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  int reconnectNowCalls = 0;
  int reconnectAfterResumeCalls = 0;
  final regimeRequests = <Map<String, Object?>>[];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  void reconnectNow() => reconnectNowCalls++;

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  @override
  void reconnectAfterResume() => reconnectAfterResumeCalls++;

  @override
  bool sendGetRegimeSnapshot(Map<String, Object?> payloadJson, {String? accountId}) {
    regimeRequests.add(payloadJson);
    return true;
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

const _eurusd = SymbolInfo(
  name: 'EURUSD',
  digits: 5,
  point: 0.00001,
  tickValue: 1,
  tickSize: 0.00001,
  volumeMin: 0.01,
  volumeMax: 100,
  volumeStep: 0.01,
  spreadPoints: 12,
  contractSize: 100000,
);

void main() {
  late _FakeWebSocketService fake;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
    container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
  });

  tearDown(() async => fake.disposeFake());

  void setState(DashboardState Function(DashboardState s) change) {
    final n = container.read(dashboardProvider.notifier);
    // ignore: invalid_use_of_protected_member
    n.state = change(n.state);
  }

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: DashboardTab())),
      ),
    );
    await tester.pump();
  }

  /// Pull down far enough to arm the indicator, let go, and wait out its
  /// settle beat.
  Future<void> pull(WidgetTester tester) async {
    await tester.fling(find.byType(Scrollable).first, const Offset(0, 400), 1200);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }

  /// Inside the test body: DashboardNotifier runs a watchdog timer, and
  /// flutter_test checks for pending timers before tearDown.
  Future<void> done(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  }

  testWidgets('with no connection, a pull retries it now', (tester) async {
    setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.disconnected));
    await pump(tester);
    await pull(tester);

    expect(fake.reconnectNowCalls, 1);
    expect(fake.reconnectAfterResumeCalls, 0);
    expect(find.byType(RefreshProgressIndicator), findsNothing, reason: 'the indicator always settles');
    await done(tester);
  });

  testWidgets('with a bridge gone quiet, a pull forces a fresh socket', (tester) async {
    setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.connected, telemetryStale: true));
    await pump(tester);
    await pull(tester);

    expect(fake.reconnectAfterResumeCalls, 1);
    expect(fake.reconnectNowCalls, 0);
    await done(tester);
  });

  testWidgets('on a healthy link, a pull re-asks for the risk reading and nothing else', (tester) async {
    // Through the socket, so the notifier counts the connect as fresh
    // telemetry and its watchdog does not flag the link as quiet. The
    // notifier must exist first: the status stream is broadcast, and an
    // event with nobody listening is simply dropped.
    container.read(dashboardProvider.notifier);
    fake.connect_();
    await tester.pump();
    setState(
      (s) => s.copyWith(
        accounts: {'a': const AccountSnapshot(balance: 1000, equity: 1000, currency: 'USD', symbolInfo: _eurusd)},
        selectedAccountId: 'a',
      ),
    );
    await pump(tester);
    final before = fake.regimeRequests.length;
    // Counted right after the indicator snaps into place (it calls onRefresh
    // ~150 ms after release): the Dashboard also re-asks on its own, slowly,
    // and waiting out the whole refresh would count that too.
    await tester.fling(find.byType(Scrollable).first, const Offset(0, 400), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(fake.regimeRequests.length, before + 1);
    expect(fake.regimeRequests.last['symbol'], 'EURUSD');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(fake.reconnectNowCalls, 0);
    expect(fake.reconnectAfterResumeCalls, 0);
    await done(tester);
  });
}
