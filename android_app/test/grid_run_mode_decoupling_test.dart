import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Let it run" and the Chandelier ATR trail are INDEPENDENT controls, pinned
/// here at the notifier layer rather than only through the Positions tab's
/// widgets.
///
/// The widget-level coverage lives in let_it_run_control_test.dart, but that
/// file renders an ExpansionTile and so is sensitive to a Flutter-SDK
/// assertion that differs between the CI pin (3.35.5) and newer local SDKs.
/// These tests drive DashboardNotifier directly, so they run identically
/// everywhere and cannot be masked by a rendering-only failure -- which is
/// exactly how the coupling regression reached CI in the first place.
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

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  /// One grid leg, so the notifier has a selected account to scope commands to.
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
  // DashboardNotifier pulls in providers that read SharedPreferences, which
  // needs both the binding and mock values before the container is built.
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeWebSocketService fake;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
    container = ProviderContainer(
      overrides: [webSocketServiceProvider.overrideWithValue(fake)],
    );
  });

  tearDown(() async {
    container.dispose();
    await fake.disposeFake();
  });

  Future<void> ready() async {
    container.read(dashboardProvider);
    fake.connect_();
    fake.emitGridLeg();
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }

  test('setGridRunMode carries both flags, so each control passes the other through', () async {
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    // Let it run ON, trail left as it is (off).
    notifier.setGridRunMode(orderId: 'grid-1', letItRun: true, trailingStop: false);
    expect(fake.runModeCalls.single, {
      'orderId': 'grid-1',
      'giveBackEnabled': false,
      'trailingStop': false,
    });
  });

  test('arming the trail leaves the give-back lock alone', () async {
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    notifier.setGridRunMode(orderId: 'grid-1', letItRun: false, trailingStop: true);
    expect(fake.runModeCalls.single, {
      'orderId': 'grid-1',
      'giveBackEnabled': true,
      'trailingStop': true,
    });
  });

  test('trailingStop:false is actually sent -- the EA needs it to disarm', () async {
    // The EA's DisarmTrailingForDeploy only runs on an explicit false. Dropping
    // the field, or never sending false, would leave a trail armed forever.
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    notifier.setGridRunMode(orderId: 'grid-1', letItRun: false, trailingStop: true);
    notifier.setGridRunMode(orderId: 'grid-1', letItRun: false, trailingStop: false);

    expect(fake.runModeCalls.last['trailingStop'], isFalse);
  });

  test('each flag is tracked separately in optimistic state', () async {
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    notifier.setGridRunMode(orderId: 'grid-1', letItRun: true, trailingStop: false);
    var state = container.read(dashboardProvider);
    expect(state.letItRunOrderIds.contains('grid-1'), isTrue);
    expect(state.trailingOrderIds.contains('grid-1'), isFalse);

    // Now arm the trail while keeping let-it-run on, the way the UI does it.
    notifier.setGridRunMode(orderId: 'grid-1', letItRun: true, trailingStop: true);
    state = container.read(dashboardProvider);
    expect(state.letItRunOrderIds.contains('grid-1'), isTrue);
    expect(state.trailingOrderIds.contains('grid-1'), isTrue);

    // Turning the trail back off must not disturb let-it-run.
    notifier.setGridRunMode(orderId: 'grid-1', letItRun: true, trailingStop: false);
    state = container.read(dashboardProvider);
    expect(state.letItRunOrderIds.contains('grid-1'), isTrue);
    expect(state.trailingOrderIds.contains('grid-1'), isFalse);
  });
}
