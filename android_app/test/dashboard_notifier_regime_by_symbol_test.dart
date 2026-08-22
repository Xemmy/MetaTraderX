import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// Same fake as dashboard_notifier_symbol_watch_test.dart -- never opens a
/// socket, just records/emits what DashboardNotifier does with it.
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

  void emitMessage(BridgeInboundMessage message) => _msgs.add(message);

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  group('DashboardNotifier MARKET_REGIME per-symbol cache', () {
    late _FakeWebSocketService fakeService;
    late DashboardNotifier notifier;

    setUp(() {
      fakeService = _FakeWebSocketService();
      notifier = DashboardNotifier(fakeService);
    });

    tearDown(() async {
      notifier.dispose();
      await fakeService.disposeFake();
    });

    Map<String, dynamic> regimePayload(String symbol, double atr) => {
          'symbol': symbol,
          'regime': 'RANGING',
          'adx': 18.0,
          'atr': atr,
          'smaSlopePips': 0.0,
          'timestamp': 1700000000000,
        };

    Future<void> emitRegime(String symbol, double atr) async {
      fakeService.emitMessage(
        BridgeBroadcastMessage(
          type: MessageType.marketRegime,
          payload: regimePayload(symbol, atr),
          timestamp: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }

    test(
      "a later symbol's MARKET_REGIME does not stomp an earlier symbol's -- "
      'regimeForSymbol must keep both, even though the single marketRegime '
      'slot only ever reflects the most recent broadcast',
      () async {
        await emitRegime('XAUUSD', 1.2);
        await emitRegime('BTCUSD', 350.0);

        expect(notifier.state.regimeForSymbol('XAUUSD')?.atr, 1.2);
        expect(notifier.state.regimeForSymbol('BTCUSD')?.atr, 350.0);
        // Case-insensitive, same tolerance as symbolInfoForSymbol/tickForSymbol.
        expect(notifier.state.regimeForSymbol('btcusd')?.atr, 350.0);
        // Unrelated to the fix, but worth pinning: the single chart-symbol
        // slot keeps its existing "last one wins" behavior.
        expect(notifier.state.marketRegime?.symbol, 'BTCUSD');
      },
    );

    test('an unsubscribed symbol has no reading', () async {
      await emitRegime('XAUUSD', 1.2);

      expect(notifier.state.regimeForSymbol('BTCUSD'), isNull);
    });
  });
}
