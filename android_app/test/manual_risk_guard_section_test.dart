import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/settings/widgets/manual_risk_guard_section.dart';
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

  void emitEaConfig({Map<String, dynamic>? manualRiskGuard, Map<String, dynamic>? virtualSlTp, String? requestId}) {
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
          if (manualRiskGuard != null) 'manualRiskGuard': manualRiskGuard,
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

Map<String, dynamic> _guard({bool enabled = false, double percent = 1.0, bool? virtual}) => {
      'effective': {'enabled': enabled, 'riskPercent': percent, if (virtual != null) 'virtual': virtual},
      'seed': {'enabled': false, 'riskPercent': 1.0, if (virtual != null) 'virtual': false},
      'settable': ['enabled', 'riskPercent', if (virtual != null) 'virtual'],
      'bounds': {
        'riskPercent': {'min': 0.01, 'max': 100},
      },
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
        child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: ManualRiskGuardSection()))),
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
    expect(find.textContaining('has no Manual Risk Guard'), findsOneWidget);
    expect(find.byKey(const ValueKey('manual-risk-enabled')), findsNothing);
    disposeContainer();
  });

  testWidgets('shows what the EA reported', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(manualRiskGuard: _guard(enabled: true, percent: 1.5));
    await settle(tester);
    final toggle = tester.widget<SwitchListTile>(find.byKey(const ValueKey('manual-risk-enabled')));
    expect(toggle.value, isTrue);
    expect(find.textContaining('1.50%'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('turning it on only sends after the confirmation, and settles on its requestId', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(manualRiskGuard: _guard());
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('manual-risk-enabled')));
    await settle(tester);
    expect(fake.sent, isEmpty, reason: 'a draft goes nowhere until Apply is confirmed');

    await tester.tap(find.byKey(const ValueKey('manual-risk-apply')));
    await settle(tester);
    expect(find.textContaining('will set the stop loss on your hand-opened trades NOW'), findsOneWidget);
    expect(fake.sent, isEmpty);

    await tester.tap(find.byKey(const ValueKey('manual-risk-confirm')));
    await settle(tester);
    expect(fake.sent, hasLength(1));
    final payload = fake.sent.single;
    expect(payload['manualRiskGuard'], {'enabled': true});
    expect(find.text('Applying…'), findsOneWidget);

    fake.emitEaConfig(manualRiskGuard: _guard(enabled: true), requestId: payload['requestId'] as String);
    await settle(tester);
    expect(find.text('Applying…'), findsNothing);
    disposeContainer();
  });

  testWidgets('refuses a percent outside the EA-reported bounds', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(manualRiskGuard: _guard());
    await settle(tester);

    await tester.tap(find.byTooltip('Edit risk percent'));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('manual-risk-percent-field')), '150');
    await tester.tap(find.text('Set'));
    await settle(tester);
    expect(find.textContaining('Enter a percent above 0, up to 100'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('manual-risk-percent-field')), '2');
    await tester.tap(find.text('Set'));
    await settle(tester);
    expect(find.textContaining('2.00%'), findsOneWidget);
    expect(find.text('1 change pending'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('a percent above 25 warns and needs an explicit acknowledgement to apply', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(manualRiskGuard: _guard(enabled: true));
    await settle(tester);

    await tester.tap(find.byTooltip('Edit risk percent'));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('manual-risk-percent-field')), '60');
    await tester.tap(find.text('Set'));
    await settle(tester);
    expect(find.byKey(const ValueKey('manual-risk-high-warning')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('manual-risk-apply')));
    await settle(tester);
    final confirm = find.byKey(const ValueKey('manual-risk-confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('manual-risk-high-ack')));
    await settle(tester);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    await tester.tap(confirm);
    await settle(tester);
    expect(fake.sent, hasLength(1));
    expect(fake.sent.single['manualRiskGuard'], {'riskPercent': 60.0});
    disposeContainer();
  });

  testWidgets('hides the virtual switch on an EA build that cannot take it', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(manualRiskGuard: _guard());
    await settle(tester);
    expect(find.byKey(const ValueKey('manual-risk-virtual')), findsNothing);
    disposeContainer();
  });

  testWidgets('making it virtual warns about the costs and sends only virtual', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(manualRiskGuard: _guard(enabled: true, virtual: false));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('manual-risk-virtual')));
    await settle(tester);
    expect(fake.sent, isEmpty, reason: 'a draft goes nowhere until Apply is confirmed');

    await tester.tap(find.byKey(const ValueKey('manual-risk-apply')));
    await settle(tester);
    expect(find.textContaining('held inside the EA, not at the broker'), findsOneWidget);
    expect(find.textContaining('VPS is down'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('manual-risk-confirm')));
    await settle(tester);
    expect(fake.sent, hasLength(1));
    expect(fake.sent.single['manualRiskGuard'], {'virtual': true});
    disposeContainer();
  });

  testWidgets('with Virtual SL/TP on, the switch shows on and is locked', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(
      manualRiskGuard: _guard(virtual: false),
      virtualSlTp: {
        'effective': {'enabled': true},
        'seed': {'enabled': false},
        'settable': ['enabled'],
        'bounds': <String, dynamic>{},
      },
    );
    await settle(tester);
    final toggle = tester.widget<SwitchListTile>(find.byKey(const ValueKey('manual-risk-virtual')));
    expect(toggle.value, isTrue);
    expect(toggle.onChanged, isNull);
    expect(find.textContaining('Covered by Virtual SL/TP'), findsOneWidget);
    disposeContainer();
  });
}
