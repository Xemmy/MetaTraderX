import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/settings/widgets/virtual_sl_tp_section.dart';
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

  void emitEaConfig({Map<String, dynamic>? virtualSlTp, String? requestId}) {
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
          if (virtualSlTp != null) 'virtualSlTp': virtualSlTp,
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

Map<String, dynamic> _group({bool enabled = false, bool seed = false, List<String> settable = const ['enabled']}) => {
      'effective': {'enabled': enabled},
      'seed': {'enabled': seed},
      'settable': settable,
      'bounds': <String, dynamic>{},
    };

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

  /// DashboardNotifier runs a periodic watchdog, so pumpAndSettle never settles.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: VirtualSlTpSection()))),
      ),
    );
    await settle(tester);
  }

  testWidgets('says so when there is no connection', (tester) async {
    await pump(tester);
    expect(find.textContaining('Not connected'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('names the older-EA case instead of showing a confident "off"', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig();
    await settle(tester);
    expect(find.textContaining('has no Virtual SL/TP'), findsOneWidget);
    expect(find.byKey(const ValueKey('virtual-sltp-enabled')), findsNothing);
    disposeContainer();
  });

  testWidgets('shows what the EA reported and flags an override of the MT5 Inputs', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(virtualSlTp: _group(enabled: false, seed: true));
    await settle(tester);
    final toggle = tester.widget<SwitchListTile>(find.byKey(const ValueKey('virtual-sltp-enabled')));
    expect(toggle.value, isFalse);
    expect(find.text('Overridden (MT5 Inputs: on)'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('turning it on warns about the missing broker stop, only sends after confirming, settles on its requestId',
      (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(virtualSlTp: _group());
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('virtual-sltp-enabled')));
    await settle(tester);
    expect(fake.sent, isEmpty, reason: 'a draft goes nowhere until Apply is confirmed');

    await tester.tap(find.byKey(const ValueKey('virtual-sltp-apply')));
    await settle(tester);
    expect(find.textContaining('NO stop or take profit at the broker'), findsOneWidget);
    expect(find.textContaining('terminal or the VPS is down'), findsOneWidget);
    expect(fake.sent, isEmpty);

    await tester.tap(find.byKey(const ValueKey('virtual-sltp-confirm')));
    await settle(tester);
    expect(fake.sent, hasLength(1));
    final payload = fake.sent.single;
    expect(payload['virtualSlTp'], {'enabled': true});
    expect(find.text('Applying…'), findsOneWidget);

    fake.emitEaConfig(virtualSlTp: _group(enabled: true), requestId: payload['requestId'] as String);
    await settle(tester);
    expect(find.text('Applying…'), findsNothing);
    disposeContainer();
  });

  testWidgets('turning it off says held levels stay enforced and sends enabled:false', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(virtualSlTp: _group(enabled: true, seed: true));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('virtual-sltp-enabled')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('virtual-sltp-apply')));
    await settle(tester);
    expect(find.textContaining('stay enforced by the'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('virtual-sltp-confirm')));
    await settle(tester);
    expect(fake.sent.single['virtualSlTp'], {'enabled': false});
    disposeContainer();
  });

  testWidgets('is read-only when the EA does not accept changes', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(virtualSlTp: _group(settable: const []));
    await settle(tester);
    final toggle = tester.widget<SwitchListTile>(find.byKey(const ValueKey('virtual-sltp-enabled')));
    expect(toggle.onChanged, isNull);
    disposeContainer();
  });
}
