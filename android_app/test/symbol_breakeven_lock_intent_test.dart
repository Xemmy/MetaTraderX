import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Symbol Breakeven SL-Lock's intent set, pinned at the notifier layer --
/// the lock-feature sibling of symbol_breakeven_intent_test.dart's coverage
/// for Auto-Close. Kept in its OWN [AccountSnapshot.symbolBreakevenLockIntent]
/// set specifically so arming/disarming one rule can never be misread as a
/// disagreement on the other -- several tests below exercise that
/// independence directly.
///
/// Widget-free for the same reason as its sibling: this sandbox runs a newer
/// Flutter than the CI pin, and these drive DashboardNotifier directly.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> lockArmCalls = [];
  final List<Map<String, Object?>> closeArmCalls = [];

  /// Set false to simulate a send that never left the app (disconnected),
  /// which must NOT record an intent -- nothing was asked of the EA.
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
  bool sendSetSymbolBreakevenLock(Map<String, Object?> payloadJson, {String? accountId}) {
    lockArmCalls.add(payloadJson);
    return sendSucceeds;
  }

  @override
  bool sendSetSymbolBreakevenClose(Map<String, Object?> payloadJson, {String? accountId}) {
    closeArmCalls.add(payloadJson);
    return sendSucceeds;
  }

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  /// A BASKET_STATUS frame: [symbols] get one open position each,
  /// [lockArmedSymbols] are reported as SL-Lock armed by the EA, and
  /// [closeArmedSymbols] as Auto-Close armed -- both independently, so tests
  /// can prove one arming set never leaks into the other's status.
  void emitStatus({
    List<String> symbols = const ['BTCUSDm'],
    List<String> lockArmedSymbols = const [],
    List<String> closeArmedSymbols = const [],
    bool locked = false,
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
          'symbolBreakevenLock': [
            for (final symbol in lockArmedSymbols)
              {
                'symbol': symbol,
                'thresholdMoney': 20.0,
                'net': 21.45,
                'locked': locked,
              },
          ],
          'symbolBreakevenClose': [
            for (final symbol in closeArmedSymbols)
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

  Future<void> ready({List<String> lockArmedSymbols = const []}) async {
    container.read(dashboardProvider);
    fake.connect_();
    fake.emitStatus(lockArmedSymbols: lockArmedSymbols);
    await settle();
  }

  test('arming records the symbol as intended, without faking the armed state', () async {
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    expect(
      notifier.setSymbolBreakevenLock(symbol: 'BTCUSDm', enabled: true, thresholdMoney: 20),
      isTrue,
    );
    expect(container.read(dashboardProvider).symbolBreakevenLockIntent, {'BTCUSDm'});

    // The switch still reads the EA, which has not confirmed anything yet.
    expect(container.read(dashboardProvider).basketStatus?.symbolBreakevenLockFor('BTCUSDm'), isNull);
  });

  test('disarming clears the intent', () async {
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    notifier.setSymbolBreakevenLock(symbol: 'BTCUSDm', enabled: true, thresholdMoney: 20);
    notifier.setSymbolBreakevenLock(symbol: 'BTCUSDm', enabled: false);
    expect(container.read(dashboardProvider).symbolBreakevenLockIntent, isEmpty);
  });

  test('a send that never left the app records nothing', () async {
    await ready();
    fake.sendSucceeds = false;
    final notifier = container.read(dashboardProvider.notifier);

    expect(
      notifier.setSymbolBreakevenLock(symbol: 'BTCUSDm', enabled: true, thresholdMoney: 20),
      isFalse,
    );
    expect(container.read(dashboardProvider).symbolBreakevenLockIntent, isEmpty);
  });

  test('intent survives an EA frame that does not report the arm -- this is the warned case', () async {
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenLock(
          symbol: 'BTCUSDm',
          enabled: true,
          thresholdMoney: 20,
        );

    fake.emitStatus(symbols: const ['BTCUSDm'], lockArmedSymbols: const []);
    await settle();

    final state = container.read(dashboardProvider);
    expect(state.symbolBreakevenLockIntent, {'BTCUSDm'});
    expect(state.basketStatus?.symbolBreakevenLockFor('BTCUSDm'), isNull);
  });

  test('intent is pruned once nothing is left open and the EA is not arming it', () async {
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenLock(
          symbol: 'BTCUSDm',
          enabled: true,
          thresholdMoney: 20,
        );

    fake.emitStatus(symbols: const [], lockArmedSymbols: const []);
    await settle();

    expect(container.read(dashboardProvider).symbolBreakevenLockIntent, isEmpty);
  });

  test('intent is kept while the EA is confirming the arm', () async {
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenLock(
          symbol: 'BTCUSDm',
          enabled: true,
          thresholdMoney: 20,
        );

    fake.emitStatus(symbols: const ['BTCUSDm'], lockArmedSymbols: const ['BTCUSDm']);
    await settle();

    final state = container.read(dashboardProvider);
    expect(state.symbolBreakevenLockIntent, {'BTCUSDm'});
    expect(state.basketStatus?.symbolBreakevenLockFor('BTCUSDm'), isNotNull);
  });

  test('intent is kept once the lock fires -- unlike Auto-Close, the rule does not vanish', () async {
    // The position is still open after an SL move, so the EA keeps reporting
    // the symbol (locked:true) rather than dropping it -- confirm the app's
    // intent tracking agrees and does not prune a still-armed, now-fired lock.
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenLock(
          symbol: 'BTCUSDm',
          enabled: true,
          thresholdMoney: 20,
        );

    fake.emitStatus(symbols: const ['BTCUSDm'], lockArmedSymbols: const ['BTCUSDm'], locked: true);
    await settle();

    final state = container.read(dashboardProvider);
    expect(state.symbolBreakevenLockIntent, {'BTCUSDm'});
    expect(state.basketStatus?.symbolBreakevenLockFor('BTCUSDm')?.locked, isTrue);
  });

  test('the wire payload carries only symbol, enabled and thresholdMoney', () async {
    await ready();
    container.read(dashboardProvider.notifier).setSymbolBreakevenLock(
          symbol: 'BTCUSDm',
          enabled: true,
          thresholdMoney: 20,
        );

    expect(fake.lockArmCalls.single, {'symbol': 'BTCUSDm', 'enabled': true, 'thresholdMoney': 20.0});
  });

  test('arming SL-Lock does not arm or affect Auto-Close intent, and vice versa', () async {
    await ready();
    final notifier = container.read(dashboardProvider.notifier);

    notifier.setSymbolBreakevenLock(symbol: 'BTCUSDm', enabled: true, thresholdMoney: 20);
    expect(container.read(dashboardProvider).symbolBreakevenLockIntent, {'BTCUSDm'});
    expect(container.read(dashboardProvider).symbolBreakevenIntent, isEmpty);
    expect(fake.closeArmCalls, isEmpty);

    notifier.setSymbolBreakevenClose(symbol: 'BTCUSDm', enabled: true);
    expect(container.read(dashboardProvider).symbolBreakevenIntent, {'BTCUSDm'});
    // Still armed -- the close arming did not disturb the lock's own intent.
    expect(container.read(dashboardProvider).symbolBreakevenLockIntent, {'BTCUSDm'});

    notifier.setSymbolBreakevenLock(symbol: 'BTCUSDm', enabled: false);
    expect(container.read(dashboardProvider).symbolBreakevenLockIntent, isEmpty);
    // Disarming the lock did not touch the close intent.
    expect(container.read(dashboardProvider).symbolBreakevenIntent, {'BTCUSDm'});
  });
}
