import 'dart:async';

import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/core/models/tick.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:android_app/features/execution/screens/execution_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The manual ticket sends exactly what it shows, once.
///
/// - The button used to re-enable the moment an order was signed, while the
///   strip still said "Sending...", so a second tap sent a second order.
/// - A stop typed on the wrong side of the market was ignored, leaving the
///   last valid distance behind it: typing 1.0860 for a Buy passes through
///   "1.08", so a stop at 1.0800 went out under a box showing 1.0860.
/// - "Indicative" was only worked out when a new tick rebuilt the row, so a
///   price that had stopped never showed it.
/// - The risk preview sized without the drawdown cap the send applies.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final orders = <Map<String, Object?>>[];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendExecuteOrder(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    orders.add(payloadJson);
    return true;
  }

  @override
  bool sendGetRegimeSnapshot(Map<String, Object?> payloadJson, {String? accountId}) => true;

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  void emit(MessageType type, Map<String, Object?> payload) =>
      _msgs.add(BridgeBroadcastMessage(type: type, payload: payload, accountId: 'a', timestamp: 1735689600000));

  void emitFill(String orderId, {String status = 'FILLED'}) => emit(MessageType.tradeUpdate, {
    'orderId': orderId,
    'ticket': 7001,
    'status': status,
    'timestamp': 1735689600000,
    'price': 1.08514,
  });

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

TickPayload _tick(double bid, double ask, {int? at}) => TickPayload(
  symbol: 'EURUSD',
  bid: bid,
  ask: ask,
  spreadPoints: 12,
  timestamp: at ?? DateTime.now().millisecondsSinceEpoch,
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

  DashboardNotifier notifier() => container.read(dashboardProvider.notifier);

  void setTick(TickPayload tick) {
    final n = notifier();
    // ignore: invalid_use_of_protected_member
    n.state = n.state.copyWith(
      accounts: {
        'a': (n.state.accounts['a'] ?? const AccountSnapshot()).copyWith(
          balance: 10000,
          equity: 10000,
          currency: 'USD',
          symbolInfo: _eurusd,
          symbolInfoBySymbol: const {'EURUSD': _eurusd},
          ticksBySymbol: {'EURUSD': tick},
        ),
      },
      selectedAccountId: 'a',
    );
  }

  /// A connected ticket on EURUSD at 1.08502 / 1.08514. Connected through the
  /// socket, so the notifier counts it as fresh telemetry and BUY is live.
  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(500, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    notifier();
    fake.connect_();
    await tester.pump();
    setTick(_tick(1.08502, 1.08514));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: ExecutionTab())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('favourite-EURUSD')));
    await tester.pumpAndSettle();
  }

  /// Inside the test body: DashboardNotifier runs a watchdog timer, and
  /// flutter_test checks for pending timers before tearDown.
  Future<void> done(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  }

  Finder slField() => find.byType(TextField).at(0);
  Finder tpField() => find.byType(TextField).at(1);
  Finder submit() => find.byType(FilledButton).last;
  FilledButton submitButton(WidgetTester tester) => tester.widget<FilledButton>(submit());
  String submitLabel(WidgetTester tester) =>
      (tester.widget<Text>(find.descendant(of: submit(), matching: find.byType(Text)))).data!;

  group('one order per tap', () {
    testWidgets('while an order is unanswered the button says so and cannot send again', (tester) async {
      await pump(tester);
      await tester.enterText(slField(), '1.08314');
      await tester.pumpAndSettle();

      await tester.tap(submit());
      await tester.pump();
      expect(fake.orders, hasLength(1));
      expect(submitLabel(tester), 'Sending…');
      expect(submitButton(tester).onPressed, isNull);

      await tester.tap(submit(), warnIfMissed: false);
      await tester.pump();
      expect(fake.orders, hasLength(1), reason: 'a second tap used to send a second order');

      fake.emitFill(fake.orders.single['orderId']! as String);
      await tester.pumpAndSettle();
      expect(submitButton(tester).onPressed, isNotNull);
      expect(submitLabel(tester), 'BUY 1.08514');
      expect(find.textContaining('Filled @1.08514'), findsOneWidget);
      await done(tester);
    });

    testWidgets('with no answer at all, it lets go after 10 s and says to check Positions', (tester) async {
      await pump(tester);
      await tester.enterText(slField(), '1.08314');
      await tester.pumpAndSettle();
      await tester.tap(submit());
      await tester.pump();
      expect(submitButton(tester).onPressed, isNull);

      await tester.pump(const Duration(seconds: 11));
      expect(submitButton(tester).onPressed, isNotNull);
      expect(find.textContaining('No answer from the EA yet'), findsOneWidget);
      await done(tester);
    });

    testWidgets('a refusal from the bridge frees the button at once', (tester) async {
      await pump(tester);
      await tester.enterText(slField(), '1.08314');
      await tester.pumpAndSettle();
      await tester.tap(submit());
      await tester.pump();

      final n = notifier();
      // ignore: invalid_use_of_protected_member
      n.state = n.state.copyWith(lastOrderFeedback: const OrderFeedback(success: false, message: 'Market closed'));
      await tester.pump();
      expect(submitButton(tester).onPressed, isNotNull);
      expect(find.textContaining('Rejected: Market closed'), findsOneWidget);
      await done(tester);
    });
  });

  group('the SL / TP boxes send only what they show', () {
    testWidgets('a stop typed past the market is refused, not swapped for an earlier distance', (tester) async {
      await pump(tester);
      // On the way to 1.0860 the box passes through "1.08" -- a perfectly
      // valid Buy stop 50 pips down -- before going past the market.
      await tester.enterText(slField(), '1.08');
      await tester.pump();
      await tester.enterText(slField(), '1.0860');
      await tester.pump(const Duration(milliseconds: 800));

      expect(find.text('A Buy stop goes below 1.08514'), findsOneWidget);
      await tester.tap(submit());
      await tester.pump();
      expect(fake.orders, isEmpty);
      expect(find.text('Stop loss: A Buy stop goes below 1.08514'), findsOneWidget);
      await done(tester);
    });

    testWidgets('the reason waits for a pause in typing', (tester) async {
      await pump(tester);
      await tester.enterText(slField(), '1.0860');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('A Buy stop goes below 1.08514'), findsNothing);
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('A Buy stop goes below 1.08514'), findsOneWidget);
      await done(tester);
    });

    testWidgets('corrected, it sends exactly the stop that was typed', (tester) async {
      await pump(tester);
      await tester.enterText(slField(), '1.0860');
      await tester.pump(const Duration(milliseconds: 800));
      await tester.enterText(slField(), '1.08314');
      await tester.pumpAndSettle();
      expect(find.text('A Buy stop goes below 1.08514'), findsNothing);

      await tester.tap(submit());
      await tester.pump();
      expect(fake.orders, hasLength(1));
      expect(fake.orders.single['stopLoss'] as double, closeTo(1.08314, 1e-9));
      await done(tester);
    });

    testWidgets('clearing the stop box leaves no stop behind it', (tester) async {
      await pump(tester);
      await tester.enterText(slField(), '1.08314');
      await tester.pumpAndSettle();
      await tester.enterText(slField(), '');
      await tester.pumpAndSettle();

      await tester.tap(submit());
      await tester.pump();
      expect(fake.orders, isEmpty);
      expect(find.text('Enter a stop loss price first'), findsOneWidget);
      await done(tester);
    });

    testWidgets('a market moving through a typed stop flags it at once', (tester) async {
      await pump(tester);
      await tester.enterText(slField(), '1.08500');
      await tester.pumpAndSettle();
      expect(find.textContaining('A Buy stop goes below'), findsNothing);

      setTick(_tick(1.08480, 1.08492));
      await tester.pump();
      expect(find.text('A Buy stop goes below 1.08492'), findsOneWidget);

      await tester.tap(submit());
      await tester.pump();
      expect(fake.orders, isEmpty);
      await done(tester);
    });

    testWidgets('a take profit on the wrong side blocks the send too', (tester) async {
      await pump(tester);
      await tester.enterText(slField(), '1.08314');
      await tester.pumpAndSettle();
      await tester.enterText(tpField(), '1.08000');
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.text('A Buy target goes above 1.08514'), findsOneWidget);

      await tester.tap(submit());
      await tester.pump();
      expect(fake.orders, isEmpty);
      expect(find.text('Take profit: A Buy target goes above 1.08514'), findsOneWidget);
      await done(tester);
    });
  });

  testWidgets('a price that stops ticking is labelled Indicative on time, and clears on the next tick', (tester) async {
    await pump(tester);
    expect(find.text('Indicative'), findsNothing);

    await tester.pump(const Duration(seconds: 9));
    expect(find.text('Indicative'), findsOneWidget, reason: 'no rebuild used to happen once ticks stopped');

    setTick(_tick(1.08503, 1.08515));
    await tester.pump();
    expect(find.text('Indicative'), findsNothing);
    await done(tester);
  });

  testWidgets('the risk preview sizes with the same drawdown cap as the send', (tester) async {
    await pump(tester);
    // 0.5% of drawdown left: a 1% risk order is trimmed to fit.
    fake.emit(MessageType.regimeSnapshot, {
      'symbol': 'EURUSD',
      'regime': 'RANGING',
      'recommended': 'STRATEGY_X_GRID',
      'adx_value': 14.2,
      'message': 'Market is consolidating.',
      'eaRegime': 'RANGING',
      'atr': 0.00092,
      'smaSlopePips': 1.4,
      'asOfMs': 1700000000000,
      'ageMs': 30000,
      'stale': false,
      'risk': {
        'maxAccountDrawdownPercent': 20,
        'usedDrawdownPercent': 19.5,
        'remainingDrawdownPercent': 0.5,
        'suggestedMaxRiskPercent': 0.5,
      },
    });
    await tester.pump();
    await tester.enterText(slField(), '1.08314');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();

    final readout = tester.widget<Text>(find.textContaining(RegExp(r'^= [0-9.]+ lots'))).data!;
    final lots = RegExp(r'^= ([0-9.]+) lots').firstMatch(readout)!.group(1)!;
    expect(find.textContaining('$lots (New)'), findsOneWidget, reason: 'preview $lots lots, same as the readout');
    await done(tester);
  });
}
