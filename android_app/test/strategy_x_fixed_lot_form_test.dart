import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/selected_symbol_provider.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/strategy_x_grid_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The X Grid form's "Fixed lot" mode, on the signal that asked for it:
/// gold buy 3607-3602, SL 3594, 0.05 lots per order, 1,000 balance at 1:1000
/// with a 50% stop-out. Pins that the previewed count is what is sent, that a
/// Half grid carries its tier, and that nothing goes out before the confirm.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final sentGrids = <Map<String, Object?>>[];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendDeployStrategyX(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    sentGrids.add(payloadJson);
    return true;
  }

  @override
  bool sendSubscribeSymbols(List<String> symbols, {String? accountId}) => true;

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  void emit(MessageType type, Map<String, dynamic> payload) {
    _msgs.add(BridgeBroadcastMessage(type: type, payload: payload, accountId: 'acct-1', timestamp: 1735689600000));
  }

  void emitAccountAndQuote() {
    emit(MessageType.accountInfo, {
      'broker': 'Demo Broker',
      'accountId': 'acct-1',
      'balance': 1000.0,
      'equity': 1000.0,
      'currency': 'USD',
      'leverage': 1000,
      'server': 'Demo',
      'marginFree': 1000.0,
      'marginSoStopOut': 50.0,
      'marginSoMode': 'PERCENT',
      'symbol': {
        'name': 'XAUUSD',
        'digits': 2,
        'point': 0.01,
        'tickValue': 1.0,
        'tickSize': 0.01,
        'volumeMin': 0.01,
        'volumeMax': 100.0,
        'volumeStep': 0.01,
        'spreadPoints': 20,
        'contractSize': 100.0,
      },
    });
    emit(MessageType.tick, {
      'symbol': 'XAUUSD',
      'bid': 3620.0,
      'ask': 3620.2,
      'spreadPoints': 20,
      'timestamp': 1735689600000,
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
    await tester.binding.setSurfaceSize(const Size(800, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          webSocketServiceProvider.overrideWithValue(fake),
          selectedSymbolProvider.overrideWith((ref) => 'XAUUSD'),
        ],
        child: const MaterialApp(home: Scaffold(body: StrategyXGridForm())),
      ),
    );
    await tester.pumpAndSettle();
    fake.connect_();
    fake.emitAccountAndQuote();
    await tester.pumpAndSettle();
  }

  Future<void> fillSignal(WidgetTester tester) async {
    await tester.enterText(find.widgetWithText(TextFormField, 'Range Start'), '3607');
    await tester.enterText(find.widgetWithText(TextFormField, 'Range End'), '3602');
    await tester.enterText(find.widgetWithText(TextFormField, 'Outer SL (price)'), '3594');
    await tester.tap(find.text('Fixed lot'));
    await tester.pumpAndSettle();
  }

  testWidgets('Half fits 9 orders of 0.05 and sends exactly that, with its tier', (tester) async {
    await pump(tester);
    await fillSignal(tester);
    await tester.tap(find.byKey(const ValueKey('fixed-lot-tier-HALF')));
    await tester.pumpAndSettle();

    expect(find.text('9 orders × 0.05 = 0.45 lots, 3607.00 → 3602.00'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('fixed-lot-auto-levels'))).data, '9');

    await tester.tap(find.text('Deploy Grid'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(fake.sentGrids, isEmpty);

    await tester.tap(find.text('Place 9 orders'));
    await tester.pumpAndSettle();
    expect(fake.sentGrids, hasLength(1));
    final sent = fake.sentGrids.single;
    expect(sent['gridLevels'], 9);
    expect(sent['lotPerLevel'], 0.05);
    expect(sent['totalRiskPercent'], 50.0);
    expect(sent['riskTier'], 'HALF');
    expect(sent['outerSL'], 3594.0);
    expect(sent.containsKey('lotWeights'), isFalse);
  });

  testWidgets('Full stops where the broker stop-out would close the account before the SL', (tester) async {
    await pump(tester);
    await fillSignal(tester);
    await tester.tap(find.byKey(const ValueKey('fixed-lot-tier-FULL')));
    await tester.pumpAndSettle();

    expect(find.text('16 orders × 0.05 = 0.80 lots, 3607.00 → 3602.00'), findsOneWidget);
    expect(find.textContaining('broker stop the account out before the SL'), findsOneWidget);
  });

  testWidgets('the 4th open part is sent and shown in the split', (tester) async {
    await pump(tester);
    await fillSignal(tester);
    await tester.tap(find.byKey(const ValueKey('fixed-lot-tier-HALF')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take-Profit Ladder'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('grid-runner-part')), matching: find.byType(Checkbox)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('3 open'), findsOneWidget);

    await tester.tap(find.text('Deploy Grid'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Place 9 orders'));
    await tester.pumpAndSettle();
    expect(fake.sentGrids.single['tpParts'], 4);
  });

  testWidgets('an ordinary max loss over 20% is refused, nothing is sent', (tester) async {
    await pump(tester);
    await fillSignal(tester);
    await tester.enterText(find.byKey(const ValueKey('fixed-lot-risk')), '30');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Deploy Grid'));
    await tester.pumpAndSettle();
    expect(find.text('Up to 20%, or Half (50%) / Full (100%)'), findsOneWidget);
    expect(fake.sentGrids, isEmpty);
  });

  testWidgets('a max loss too small for two orders blocks the deploy button', (tester) async {
    await pump(tester);
    await fillSignal(tester);
    await tester.tap(find.text('5%'));
    await tester.pumpAndSettle();

    expect(find.text('Fewer than 2 orders fit'), findsOneWidget);
    expect(find.byKey(const ValueKey('fixed-lot-preview-error')), findsOneWidget);
  });
}
