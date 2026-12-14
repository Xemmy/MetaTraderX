import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/positions/widgets/sheets/scale_in_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scale In: the risk preview must use the EA's (distance / tickSize) *
/// tickValue formula (it divided by the pip size and showed ~1/10 of the
/// real loss on 3/5-digit symbols), accept a decimal comma, and refuse a
/// stop on the wrong side of the live price for this market order.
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

  void emit(MessageType type, Map<String, dynamic> payload) =>
      _msgs.add(BridgeBroadcastMessage(type: type, payload: payload, timestamp: 1700000000000));

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  late _FakeWebSocketService fake;
  Object? popped;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
    popped = null;
  });

  tearDown(() async {
    await fake.disposeFake();
  });

  Future<void> pump(WidgetTester tester, {required OrderSide side, bool withPrice = true}) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fake)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    popped = await showModalBottomSheet<Object?>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => ScaleInSheet(symbol: 'EURUSD', side: side),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (withPrice) {
      // Realistic 5-digit EURUSD: tick 0.00001 worth 1.00 per lot.
      fake.emit(MessageType.symbolInfo, {
        'name': 'EURUSD',
        'digits': 5,
        'point': 0.00001,
        'tickValue': 1.0,
        'tickSize': 0.00001,
        'volumeMin': 0.01,
        'volumeMax': 100.0,
        'volumeStep': 0.01,
        'spreadPoints': 10,
        'contractSize': 100000.0,
      });
      fake.emit(MessageType.tick, {
        'symbol': 'EURUSD',
        'bid': 1.10000,
        'ask': 1.10010,
        'spreadPoints': 10,
        'timestamp': 1700000000000,
      });
      await tester.pumpAndSettle();
    }
  }

  Future<void> fill(WidgetTester tester, {required String volume, required String stopLoss}) async {
    await tester.enterText(find.widgetWithText(TextField, 'Volume (lots)'), volume);
    await tester.enterText(find.widgetWithText(TextField, 'Stop loss (price, required)'), stopLoss);
    await tester.pumpAndSettle();
  }

  testWidgets('new risk is the real loss at the stop: 1 lot, 200 pips = 2000.00, not 200.00', (tester) async {
    await pump(tester, side: OrderSide.buy);
    // BUY entry at ask 1.10010, stop 1.08010 -> 0.02 = 2000 ticks x 1.00 x 1 lot.
    await fill(tester, volume: '1', stopLoss: '1.08010');

    expect(find.textContaining('2,000.00'), findsWidgets);
  });

  testWidgets('accepts a decimal comma in lots and stop loss', (tester) async {
    await pump(tester, side: OrderSide.buy);
    await fill(tester, volume: '0,5', stopLoss: '1,08010');
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    expect(popped, isNotNull);
    final result = popped! as ({double volume, double stopLoss});
    expect(result.volume, 0.5);
    expect(result.stopLoss, closeTo(1.0801, 1e-9));
  });

  testWidgets('refuses a BUY stop above the live price', (tester) async {
    await pump(tester, side: OrderSide.buy);
    await fill(tester, volume: '1', stopLoss: '1.20000');
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    expect(popped, isNull);
    expect(find.textContaining('must be below the current ask'), findsOneWidget);
  });

  testWidgets('refuses a SELL stop below the live price', (tester) async {
    await pump(tester, side: OrderSide.sell);
    await fill(tester, volume: '1', stopLoss: '1.00000');
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    expect(popped, isNull);
    expect(find.textContaining('must be above the current bid'), findsOneWidget);
  });

  testWidgets('without a live price it waits instead of skipping the side check', (tester) async {
    await pump(tester, side: OrderSide.buy, withPrice: false);
    await fill(tester, volume: '1', stopLoss: '1.08000');
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    expect(popped, isNull);
    expect(find.textContaining('Waiting for a live EURUSD price'), findsOneWidget);
  });
}
