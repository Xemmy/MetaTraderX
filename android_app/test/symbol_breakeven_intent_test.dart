import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Symbol Breakeven Auto-Close's intent set, pinned at the notifier layer.
///
/// The EA holds its arm table in RAM with no persistence, so a restart disarms
/// every symbol and leaves nothing but an absence behind. This set records what
/// the app ASKED for so that absence can be named -- while the switch itself
/// keeps reading the EA's own BASKET_STATUS, never this.
///
/// Widget-free on purpose: this sandbox runs a newer Flutter than the CI pin
/// (3.35.5), and a rendering assertion that differs between them has masked a
/// real regression before. These drive DashboardNotifier directly and behave
/// identically everywhere.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> armCalls = [];

  /// Set false to simulate a send that never left the app (disconnected), which
  /// must NOT record an intent -- nothing was asked of the EA.
  bool sendSucceeds = true;

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendSetSymbolBreakevenClose(Map<String, Object?> payloadJson, {String? accountId}) {
    armCalls.add(payloadJson);
    return sendSucceeds;
  }

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  /// A BASKET_STATUS frame: [symbols] get one open position each, and
  /// [armedSymbols] are reported as armed by the EA.
  void emitStatus({
    List<String> symbols = const ['BTCUSDm'],
    List<String> armedSymbols = const [],
  }) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          'totalFloatingPnl': 21.45,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': [
            for (var i = 0; i < symbols.length; i++)
              {
                'ticket': 2000 + i,
                'orderId': 'ord-$i',
                'tranche': 'A-Scalp',
                'symbol': symbols[i],
                'floatingPnl': 21.45,
                'swap': 0.0,
                'commission': 0.0,
                'direction': 'BUY',
                'volume': 1.69,
                'openPrice': 63016.82,
              },
          ],
          'symbolBreakevenClose': [
            for (final symbol in armedSymbols)
              {
                'symbol': symbol,
                'flatFloor': 2.0,
                'spreadMult': 3.0,
                'pctOfPrice': 0.001,
                'net': 21.45,
                'buffer': 106.50,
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

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

  Future<void> ready({List<String> armedSymbols = const []}) async {
    container.read(dashboardProvider);
    fake.connect_();
    fake.emitStatus(armedSymbols: armedSymbols);
    await settle();
  }

  test('arming records the symbol as intended, without faking the armed state', () async {
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    expect(notifier.setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: true), isTrue);
    expect(container.read(dashboardProvider).symbolBreakevenIntent, {'BTCUSDm'});

    // The switch still reads the EA, which has not confirmed anything yet.
    expect(container.read(dashboardProvider).basketStatus?.symbolBreakevenCloseFor('BTCUSDm'), isNull);
  });

  test('disarming clears the intent', () async {
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    notifier.setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: true);
    notifier.setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: false);
    expect(container.read(dashboardProvider).symbolBreakevenIntent, isEmpty);
  });

  test('a send that never left the app records nothing', () async {
    await ready();
    fake.sendSucceeds = false;
    final notifier = container.read(dashboardProvider.notifier);

    expect(notifier.setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: true), isFalse);
    expect(container.read(dashboardProvider).symbolBreakevenIntent, isEmpty);
  });

  test('intent survives an EA frame that does not report the arm -- this is the warned case', () async {
    // Exactly the EA-restart shape: the app asked, the symbol still has a
    // position, and the EA's arm list is empty.
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: true);

    fake.emitStatus(symbols: const ['BTCUSDm'], armedSymbols: const []);
    await settle();

    final state = container.read(dashboardProvider);
    expect(state.symbolBreakevenIntent, {'BTCUSDm'});
    expect(state.basketStatus?.symbolBreakevenCloseFor('BTCUSDm'), isNull);
  });

  test('intent is pruned once the rule fires -- no arm reported and nothing left open', () async {
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: true);

    // The one-shot fired: it closed every BTCUSDm position and dropped the slot.
    fake.emitStatus(symbols: const [], armedSymbols: const []);
    await settle();

    expect(container.read(dashboardProvider).symbolBreakevenIntent, isEmpty);
  });

  test('intent is kept while the EA is confirming the arm', () async {
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: true);

    fake.emitStatus(symbols: const ['BTCUSDm'], armedSymbols: const ['BTCUSDm']);
    await settle();

    final state = container.read(dashboardProvider);
    expect(state.symbolBreakevenIntent, {'BTCUSDm'});
    expect(state.basketStatus?.symbolBreakevenCloseFor('BTCUSDm'), isNotNull);
  });

  test('the wire payload carries only symbol and enabled -- no app-side overrides', () async {
    // Why the arm-lost warning needs no new message type: every validation
    // rejection branch in the EA's HandleSetSymbolBreakevenClose is
    // unreachable from here, so a restart and a full arm table are the only
    // reachable failures, and both show up as this disagreement.
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: true);

    expect(fake.armCalls.single, {'symbol': 'BTCUSDm', 'enabled': true});
  });

  test('the wire payload carries buffer overrides when the caller sets them', () async {
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenClose(
      symbol: 'BTCUSDm',
      enabled: true,
      targetProfitMoney: 100.0,
      flatFloor: 1.5,
      spreadMult: 2.0,
      pctOfPrice: 0.0005,
    );

    expect(fake.armCalls.single, {
      'symbol': 'BTCUSDm',
      'enabled': true,
      'flatFloor': 1.5,
      'spreadMult': 2.0,
      'pctOfPrice': 0.0005,
      'targetProfitMoney': 100.0,
    });
  });
}
