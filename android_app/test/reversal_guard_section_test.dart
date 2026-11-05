import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/settings/widgets/reversal_guard_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<Map<String, Object?>> sent = [];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendSetEaConfig(Map<String, Object?> payloadJson, {String? accountId}) {
    sent.add(payloadJson);
    return true;
  }

  void connect_() => _status.add(WebSocketConnectionStatus.connected);

  void emitEaConfig({Map<String, dynamic>? reversalGuard, String? requestId}) {
    final rescue = {
      'maxConcurrent': 3,
      'defaultHedgeRatio': 1.0,
      'defaultHedgeSlDistance': 15.0,
      'defaultHarvest': 25.0,
      'rehedgeUsd': 7.5,
      'maxCyclesCeiling': 10,
      'maxHedgesCeiling': 12,
      'maxLossMoney': 50.0,
    };
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.eaConfig,
        payload: {
          'rescue': {'effective': rescue, 'seed': rescue, 'settable': <String>[], 'bounds': {}},
          if (reversalGuard != null) 'reversalGuard': reversalGuard,
          'activeRescues': 0,
          'persisted': true,
          if (requestId != null) 'requestId': requestId,
          'timestamp': 1735689600000,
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

Map<String, dynamic> _guard({bool enabled = false, double arm = 20, double give = 40, double lock = 5, bool candle = true}) {
  Map<String, Object> values(bool on) => {
        'enabled': on,
        'armMoney': arm,
        'givebackPercent': give,
        'lockMoney': lock,
        'candleSignal': candle,
        'timeframe': 'M1',
        'minBodyPoints': 0,
      };
  return {
    'effective': values(enabled),
    'seed': values(false),
    'settable': ['enabled', 'armMoney', 'givebackPercent', 'lockMoney', 'candleSignal', 'timeframe', 'minBodyPoints'],
    'bounds': {
      'armMoney': {'min': 0.01, 'max': 1000000},
      'givebackPercent': {'min': 5, 'max': 95},
      'lockMoney': {'min': 0, 'max': 1000000},
      'minBodyPoints': {'min': 0, 'max': 100000},
    },
  };
}

/// Settings -> Close on Reversal: the card that switches on a feature which
/// CLOSES trades by itself, so the confirmation must say when it will.
void main() {
  late _FakeWebSocketService fake;
  late ProviderContainer container;
  var disposed = false;

  void disposeContainer() {
    if (disposed) return;
    disposed = true;
    container.dispose();
  }

  setUp(() {
    fake = _FakeWebSocketService();
    disposed = false;
    container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
  });

  tearDown(() async {
    disposeContainer();
    await fake.disposeFake();
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: ReversalGuardSection()))),
      ),
    );
    await settle(tester);
  }

  testWidgets('names the older-EA case instead of showing a confident "off"', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig();
    await settle(tester);
    expect(find.textContaining('has no Close on Reversal'), findsOneWidget);
    expect(find.byKey(const ValueKey('reversal-enabled')), findsNothing);
    disposeContainer();
  });

  testWidgets('shows what the EA reported', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(reversalGuard: _guard(enabled: true, give: 30));
    await settle(tester);
    final toggle = tester.widget<SwitchListTile>(find.byKey(const ValueKey('reversal-enabled')));
    expect(toggle.value, isTrue);
    expect(find.text('30% of the peak profit, then close'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('turning it on only sends after a confirmation that says it closes trades', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(reversalGuard: _guard());
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('reversal-enabled')));
    await settle(tester);
    expect(fake.sent, isEmpty, reason: 'a draft goes nowhere until Apply is confirmed');

    await tester.tap(find.byKey(const ValueKey('reversal-apply')));
    await settle(tester);
    expect(find.textContaining('will CLOSE all trades on a pair and direction'), findsOneWidget);
    expect(find.textContaining('never at a loss'), findsOneWidget);
    expect(fake.sent, isEmpty);

    await tester.tap(find.byKey(const ValueKey('reversal-confirm')));
    await settle(tester);
    expect(fake.sent.single['reversalGuard'], {'enabled': true});
    expect(find.text('Applying…'), findsOneWidget);

    fake.emitEaConfig(reversalGuard: _guard(enabled: true), requestId: fake.sent.single['requestId'] as String);
    await settle(tester);
    expect(find.text('Applying…'), findsNothing);
    disposeContainer();
  });

  testWidgets('the kept profit must stay below the arming level', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(reversalGuard: _guard(arm: 20));
    await settle(tester);

    await tester.tap(find.byTooltip('Edit Never close below a profit of (account currency)'));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('reversal-value-field')), '20');
    await tester.tap(find.text('Set'));
    await settle(tester);
    expect(find.textContaining('below 20'), findsWidgets);

    await tester.enterText(find.byKey(const ValueKey('reversal-value-field')), '8');
    await tester.tap(find.text('Set'));
    await settle(tester);
    expect(find.text('1 change pending'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reversal-apply')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('reversal-confirm')));
    await settle(tester);
    expect(fake.sent.single['reversalGuard'], {'lockMoney': 8.0});
    disposeContainer();
  });

  testWidgets('picking a timeframe sends only the timeframe', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(reversalGuard: _guard(enabled: true));
    await settle(tester);
    await tester.tap(find.text('M5'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('reversal-apply')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('reversal-confirm')));
    await settle(tester);
    expect(fake.sent.single['reversalGuard'], {'timeframe': 'M5'});
    disposeContainer();
  });
}
