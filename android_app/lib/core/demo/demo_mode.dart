import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/bridge_inbound_message.dart';
import '../network/connection_status.dart';
import '../network/websocket_service.dart';

/// True while the app is showing sample data instead of a real bridge.
///
/// Deliberately NOT persisted: a demo must never survive a restart, or it
/// could be mistaken for a live account.
final demoModeProvider = StateProvider<bool>((ref) => false);

/// Account id every demo frame carries.
const String kDemoAccountId = 'DEMO-0000';

/// Sample TRADING_PLAN_STATE frame (same shape as the bridge's), so the demo
/// shows the plan strip and the Trading plan screen with something in them.
Map<String, Object?> demoTradingPlanFrame(int nowMs) {
  const dayMs = 86400000;
  final dayStart = nowMs - nowMs % dayMs;
  return {
    'type': 'TRADING_PLAN_STATE',
    'timestamp': nowMs,
    'accountId': kDemoAccountId,
    'payload': {
      'accountId': kDemoAccountId,
      'plan': {
        'rules': {
          'dailyLossLimitPercent': 2,
          'maxEntriesPerDay': 5,
          'cooldown': {'afterLosses': 2, 'minutes': 30},
        },
        'dayOffsetMinutes': 0,
        'commitment': true,
        'updatedAt': nowMs,
      },
      'pending': null,
      'day': {
        'startedAt': dayStart,
        'endsAt': dayStart + dayMs,
        'startBalance': 10000.0,
        'entries': 2,
        'refusals': 0,
        'breaks': 0,
        'peakGainPercent': 2.6,
      },
      'week': {'startedAt': dayStart, 'endsAt': dayStart + 7 * dayMs, 'startBalance': 10000.0},
      'lock': null,
      'consecutiveLosses': 0,
      'asOf': nowMs,
    },
  };
}

/// Sample ACCOUNT_INFO frame (same shape as the EA's).
Map<String, Object?> demoAccountInfoFrame(int nowMs, {double equity = 10250.40}) => {
      'type': 'ACCOUNT_INFO',
      'timestamp': nowMs,
      'accountId': kDemoAccountId,
      'payload': {
        'broker': 'Demo Broker',
        'accountId': kDemoAccountId,
        'balance': 10000.0,
        'equity': equity,
        'currency': 'USD',
        'leverage': 100,
        'server': 'Demo-Server',
        'spread': 0.25,
      },
    };

/// Sample TICK frame for a gently wandering gold price. [step] drives it, so
/// the same step always gives the same price (testable, no randomness).
Map<String, Object?> demoTickFrame(int nowMs, int step) {
  final mid = 2350.0 + 4.0 * math.sin(step / 7.0);
  const spread = 0.25;
  return {
    'type': 'TICK',
    'timestamp': nowMs,
    'accountId': kDemoAccountId,
    'payload': {
      'symbol': 'XAUUSD',
      'bid': double.parse((mid - spread / 2).toStringAsFixed(2)),
      'ask': double.parse((mid + spread / 2).toStringAsFixed(2)),
      'spreadPoints': 25.0,
      'timestamp': nowMs,
    },
  };
}

/// A stand-in for [WebSocketService] that feeds sample data and never opens a
/// socket. Every send is refused (the base class only transmits on a live
/// channel, and there is none), so nothing a user taps in demo mode can reach
/// a bridge or a broker.
class DemoWebSocketService extends WebSocketService {
  DemoWebSocketService() : super(url: 'wss://demo.invalid', hmacSecret: 'demo');

  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();
  Timer? _timer;
  int _step = 0;
  bool _closed = false;

  @override
  WebSocketConnectionStatus get status => WebSocketConnectionStatus.connected;
  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  void connect() {
    _timer?.cancel();
    Timer.run(_emit);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _emit());
  }

  void _emit() {
    if (_closed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _msgs.add(BridgeInboundMessage.fromJson(demoAccountInfoFrame(now, equity: 10250.40 + (_step % 10) * 1.5)));
    if (_step == 0) _msgs.add(BridgeInboundMessage.fromJson(demoTradingPlanFrame(now)));
    _msgs.add(BridgeInboundMessage.fromJson(demoTickFrame(now, _step++)));
    _latency.add(42);
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    unawaited(_status.close());
    unawaited(_msgs.close());
    unawaited(_err.close());
    unawaited(_latency.close());
    super.dispose();
  }
}
