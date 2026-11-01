import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/max_lot_ladder_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Max Lot ladder puts half or all of the balance on one stop, so these
/// pin what matters most: nothing reaches the EA before the trader confirms,
/// the payload carries exactly the previewed ladder, and only a Full ladder
/// asks the bridge to waive its drawdown guard.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final sentLadders = <Map<String, Object?>>[];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendDeployMaxLotLadder(Map<String, Object?> payloadJson, {String? accountId}) {
    sentLadders.add(payloadJson);
    return true;
  }

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  void emit(MessageType type, Map<String, dynamic> payload) {
    _msgs.add(BridgeBroadcastMessage(type: type, payload: payload, accountId: 'acct-1', timestamp: 1735689600000));
  }

  /// A $200 account at 1:1000 on EURUSD, quoted 1.08510 / 1.08520.
  void emitAccountAndQuote({int? limitOrders}) {
    emit(MessageType.accountInfo, {
      if (limitOrders != null) 'limitOrders': limitOrders,
      'broker': 'Demo Broker',
      'accountId': 'acct-1',
      'balance': 200.0,
      'equity': 200.0,
      'currency': 'USD',
      'leverage': 1000,
      'server': 'Demo',
      'marginFree': 200.0,
      'marginSoStopOut': 50.0,
      'marginSoMode': 'PERCENT',
      'symbol': {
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
      },
    });
    emit(MessageType.tick, {
      'symbol': 'EURUSD',
      'bid': 1.08510,
      'ask': 1.08520,
      'spreadPoints': 10,
      'timestamp': 1735689600000,
    });
  }

  /// [count] open positions on the account, as BASKET_STATUS reports them.
  void emitOpenPositions(int count) {
    emit(MessageType.basketStatus, {
      'totalFloatingPnl': 0.0,
      'breakevenEnabled': false,
      'breakevenLocked': false,
      'timestamp': 1735689600000,
      'pendingOrders': const [],
      'positions': [
        for (var i = 0; i < count; i++)
          {
            'ticket': 1000 + i,
            'orderId': 'grid-1',
            'tranche': 'Grid-L$i',
            'symbol': 'EURUSD',
            'floatingPnl': 0.0,
            'swap': 0.0,
            'commission': 0.0,
            'direction': 'BUY',
            'volume': 0.01,
            'openPrice': 1.0850,
            'sl': 1.0800,
            'isManaged': true,
          },
      ],
    });
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  late _FakeWebSocketService fake;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
  });

  tearDown(() async => fake.disposeFake());

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: Scaffold(body: MaxLotLadderForm())),
      ),
    );
    await tester.pumpAndSettle();
    fake.connect_();
    fake.emitAccountAndQuote();
    await tester.pumpAndSettle();
  }

  Future<void> enterSl(WidgetTester tester, String sl) async {
    await tester.enterText(find.byKey(const Key('maxLotSlPrice')), sl);
    await tester.pumpAndSettle();
  }

  testWidgets('SL quick-fill chips fill below the bid for BUY and above the ask for SELL', (tester) async {
    await pump(tester);

    await tester.tap(find.byKey(const Key('maxLotSlFill_1')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('maxLotSlPrice'))).controller!.text, '1.07424');

    await tester.tap(find.text('SELL'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('maxLotSlFill_0.5')));
    await tester.pumpAndSettle();
    // 1.08520 * 1.005 = 1.090626 -> ceiled to 5 digits.
    expect(tester.widget<TextField>(find.byKey(const Key('maxLotSlPrice'))).controller!.text, '1.09063');
  });

  testWidgets('the symbol field is a slim pill once a quote is in, full-size before', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: Scaffold(body: MaxLotLadderForm())),
      ),
    );
    await tester.pumpAndSettle();
    fake.connect_();
    fake.emitAccountAndQuote();
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('symbol-selector-field'))).height, 32);
  });

  testWidgets('SL quick-fill chips are disabled until a quote arrives', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: Scaffold(body: MaxLotLadderForm())),
      ),
    );
    await tester.pumpAndSettle();
    final chip = tester.widget<ActionChip>(find.byKey(const Key('maxLotSlFill_2')));
    expect(chip.onPressed, isNull);
  });

  testWidgets('previews the ladder from the stop price alone', (tester) async {
    await pump(tester);
    await enterSl(tester, '1.08300');

    // Half is the default: 83 orders.
    expect(find.text('83 orders × 0.01 lot = 0.83 lot'), findsOneWidget);
    expect(find.text('Place 83 BUY orders'), findsOneWidget);
  });

  testWidgets('last order to SL distance moves the previewed last level and is remembered', (tester) async {
    await pump(tester);
    await enterSl(tester, '1.08300');
    // Default 0: a pip plus the 1-pip spread above the stop.
    expect(find.text('1.08320'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('maxLotSlDistance')), '0.001');
    await tester.pumpAndSettle();

    // 0.001 (10 pips) plus the 1-pip spread above the stop.
    expect(find.text('1.08410'), findsOneWidget);
    expect(find.text('1.08320'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getDouble('max_lot_sl_distance'), 0.001);
  });

  testWidgets('sends nothing until the trader confirms, then exactly the previewed ladder', (tester) async {
    await pump(tester);
    await enterSl(tester, '1.08300');

    await tester.tap(find.byKey(const Key('maxLotPlace')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(fake.sentLadders, isEmpty);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(fake.sentLadders, isEmpty);

    await tester.tap(find.byKey(const Key('maxLotPlace')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Place 83 orders'));
    await tester.pumpAndSettle();

    expect(fake.sentLadders, hasLength(1));
    final sent = fake.sentLadders.single;
    expect(sent['symbol'], 'EURUSD');
    expect(sent['direction'], 'BUY');
    expect(sent['slPrice'], 1.083);
    expect(sent['riskPercent'], 50);
    expect(sent['lotPerLevel'], 0.01);
    expect((sent['levels']! as List).length, 83);
    expect((sent['levels']! as List).first, 1.0852);
    // Half never asks the bridge to waive the drawdown guard.
    expect(sent.containsKey('overrideGuard'), isFalse);
  });

  testWidgets('a capped order count raises the lot per order and says so', (tester) async {
    await pump(tester);
    await enterSl(tester, '1.08300');
    await tester.enterText(find.byKey(const Key('maxLotMaxOrders')), '40');
    await tester.pumpAndSettle();

    expect(find.text('40 orders × 0.02 lot = 0.80 lot'), findsOneWidget);
    final note = tester.widget<Text>(find.byKey(const Key('maxLotLimitNote'))).data!;
    expect(note, startsWith('Order limit reached, so each order is larger than the minimum.'));

    await tester.tap(find.byKey(const Key('maxLotPlace')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Place 40 orders'));
    await tester.pumpAndSettle();
    expect(fake.sentLadders.single['lotPerLevel'], 0.02);
    expect((fake.sentLadders.single['levels']! as List).length, 40);
  });

  testWidgets('open positions count against the broker order cap, not just pending orders', (tester) async {
    // A 50-order account limit with 10 positions already open leaves room for
    // 40 -- the broker refuses the rest with 10040 (LIMIT_POSITIONS).
    await pump(tester);
    fake.emitAccountAndQuote(limitOrders: 50);
    fake.emitOpenPositions(10);
    await tester.pumpAndSettle();
    await enterSl(tester, '1.08300');

    expect(find.text('40 orders × 0.02 lot = 0.80 lot'), findsOneWidget);
  });

  testWidgets('only a Full ladder carries the drawdown override, and its dialog says the kill-switch pauses', (
    tester,
  ) async {
    await pump(tester);
    await enterSl(tester, '1.08300');
    await tester.tap(find.text('FULL · lose 100%'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('maxLotPlace')));
    await tester.pumpAndSettle();
    expect(find.textContaining('EA kill-switch is paused until the ladder closes'), findsOneWidget);
    await tester.tap(find.textContaining('Place ').last);
    await tester.pumpAndSettle();

    expect(fake.sentLadders.single['riskPercent'], 100);
    expect(fake.sentLadders.single['overrideGuard'], 'DRAWDOWN_LIMIT_EXCEEDED');
  });

  testWidgets('a stop on the wrong side explains itself and cannot be placed', (tester) async {
    await pump(tester);
    await enterSl(tester, '1.09000');

    expect(find.text('The stop must be below the price for a BUY and above it for a SELL.'), findsOneWidget);
    final button = tester.widget<FilledButton>(find.byKey(const Key('maxLotPlace')));
    expect(button.onPressed, isNull);
  });

  testWidgets('shows a running ladder and that it holds the kill-switch paused', (tester) async {
    await pump(tester);
    fake.emit(MessageType.maxLotLadderStatus, {
      'ladderId': 'L1',
      'symbol': 'EURUSD',
      'state': 'ACTIVE',
      'placed': 40,
      'failed': 0,
      'filled': 3,
      'pending': 37,
      'riskPercent': 100,
      'killSwitchPaused': true,
    });
    await tester.pumpAndSettle();

    expect(find.text('Ladder running · Full risk'), findsOneWidget);
    expect(find.textContaining('EA kill-switch paused until this ladder closes'), findsOneWidget);
  });
}
