import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/settings/widgets/ea_tuning_section.dart';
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

  /// Emits an EA_CONFIG frame. [withGridBreakeven] false models an EA build
  /// older than the feature, which must degrade to "not reported".
  void emitEaConfig({
    bool enabled = false,
    double triggerPoints = 0,
    double triggerMoney = 0,
    bool seedEnabled = false,
    double seedTriggerPoints = 0,
    double seedTriggerMoney = 0,
    String? requestId,
    List<String>? notes,
    List<String> gridBreakevenSettable = const ['enabled', 'triggerPoints', 'triggerMoney'],
    bool withGridBreakeven = true,
  }) {
    Map<String, dynamic> rescueValues() => {
          'maxConcurrent': 1000,
          'defaultHedgeRatio': 1.0,
          'defaultHedgeSlDistance': 15.0,
          'defaultHarvest': 25.0,
          'rehedgeUsd': 7.5,
          'maxCyclesCeiling': 10,
          'maxHedgesCeiling': 12,
          'maxLossMoney': 50.0,
          'maxMarginFraction': 0.5,
          'minSlSpreadMult': 5.0,
          'submitTimeoutMs': 10000,
          'closeTimeoutSec': 60,
          'maxFailedSubmits': 3,
          'magicOffset': 1700000,
          'adoptForeignMagic': false,
        };

    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.eaConfig,
        payload: {
          'rescue': {
            'effective': rescueValues(),
            'seed': rescueValues(),
            'settable': const <String>[],
            'bounds': const <String, dynamic>{},
          },
          if (withGridBreakeven)
            'gridBreakeven': {
              'effective': {
                'enabled': enabled,
                'triggerPoints': triggerPoints,
                'triggerMoney': triggerMoney,
              },
              'seed': {
                'enabled': seedEnabled,
                'triggerPoints': seedTriggerPoints,
                'triggerMoney': seedTriggerMoney,
              },
              'settable': gridBreakevenSettable,
              'bounds': {
                'triggerPoints': {'min': 0, 'max': 1000000},
                'triggerMoney': {'min': 0, 'max': 1000000},
              },
            },
          'activeRescues': 0,
          'persisted': false,
          if (requestId != null) 'requestId': requestId,
          if (notes != null) 'notes': notes,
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
    container = ProviderContainer(
      overrides: [webSocketServiceProvider.overrideWithValue(fake)],
    );
  });

  tearDown(() async {
    disposeContainer();
    await fake.disposeFake();
  });

  /// DashboardNotifier runs a 1-second periodic watchdog, so pumpAndSettle
  /// would never settle. Pump a bounded span instead.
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
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: GridBreakevenTuningSection())),
        ),
      ),
    );
    await settle(tester);
  }

  group('GridBreakevenTuningSection degraded states', () {
    testWidgets('says the EA has not reported yet while disconnected', (tester) async {
      await pump(tester);
      expect(find.textContaining('Not connected'), findsOneWidget);

      disposeContainer();
    });

    testWidgets('an EA build without the feature says so rather than showing a confident OFF',
        (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(withGridBreakeven: false);
      await settle(tester);

      expect(find.textContaining('does not report the Grid Breakeven Lock'), findsOneWidget);
      expect(find.byType(Switch), findsNothing);

      disposeContainer();
    });

    testWidgets('a build that reports but accepts no changes disables the controls', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(gridBreakevenSettable: const []);
      await settle(tester);

      expect(find.textContaining('does not accept changes'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);

      disposeContainer();
    });
  });

  group('GridBreakevenTuningSection loaded', () {
    testWidgets('renders the switch and both triggers, showing 0 as "off"', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: false, triggerPoints: 0, triggerMoney: 0);
      await settle(tester);

      expect(find.text('Move grid stops to breakeven'), findsOneWidget);
      expect(find.text('Move stop to breakeven after profit of (points)'), findsOneWidget);
      expect(find.text('or after profit of (account currency)'), findsOneWidget);
      // A bare "0.00" would read as "moves immediately" -- the opposite of
      // what 0 means here.
      expect(find.text('off'), findsNWidgets(2));

      disposeContainer();
    });

    testWidgets('formats a set points trigger and a set money trigger differently', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: true, triggerPoints: 200, triggerMoney: 15);
      await settle(tester);

      expect(find.text('200.00 pts'), findsOneWidget);
      expect(find.text('\$15.00'), findsOneWidget);

      disposeContainer();
    });

    testWidgets('warns when the switch is on but both triggers are 0', (tester) async {
      // The trap this feature could otherwise set: a switch that reads as
      // armed and moves nothing.
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: true, triggerPoints: 0, triggerMoney: 0);
      await settle(tester);

      expect(find.textContaining('no leg will ever be moved'), findsOneWidget);

      disposeContainer();
    });

    testWidgets('does not warn when the switch is off with both triggers at 0', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: false, triggerPoints: 0, triggerMoney: 0);
      await settle(tester);

      expect(find.textContaining('no leg will ever be moved'), findsNothing);

      disposeContainer();
    });

    testWidgets('shows the seed value when a runtime override is in force', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: true, seedEnabled: false, triggerPoints: 300, seedTriggerPoints: 0);
      await settle(tester);

      expect(find.text('default OFF'), findsOneWidget);
      expect(find.text('default off'), findsOneWidget);

      disposeContainer();
    });
  });

  group('GridBreakevenTuningSection writing', () {
    testWidgets('staging the switch shows a pending change and sends only that field', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: false, triggerPoints: 200);
      await settle(tester);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      expect(find.text('1 change pending'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      expect(fake.sent, hasLength(1));
      expect(fake.sent.single['gridBreakeven'], {'enabled': true});
      expect(fake.sent.single['requestId'], isNotNull);

      disposeContainer();
    });

    testWidgets('editing a trigger to 0 sends 0 rather than dropping the field', (tester) async {
      // Dropping it would leave the EA running the old threshold while the UI
      // showed "off".
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: true, triggerPoints: 200);
      await settle(tester);

      await tester.tap(find.text('Move stop to breakeven after profit of (points)'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, '0');
      await tester.tap(find.widgetWithText(FilledButton, 'Set'));
      await settle(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      expect(fake.sent.single['gridBreakeven'], {'triggerPoints': 0.0});

      disposeContainer();
    });

    testWidgets('a value outside the EA-reported bounds is refused in the dialog', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: true);
      await settle(tester);

      await tester.tap(find.text('or after profit of (account currency)'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, '-5');
      await tester.tap(find.widgetWithText(FilledButton, 'Set'));
      await settle(tester);

      expect(find.textContaining('or more'), findsOneWidget);
      expect(fake.sent, isEmpty);

      disposeContainer();
    });

    testWidgets('Discard clears every staged edit', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: false, triggerPoints: 200);
      await settle(tester);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      expect(find.text('1 change pending'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Discard'));
      await settle(tester);

      expect(find.text('1 change pending'), findsNothing);
      expect(fake.sent, isEmpty);

      disposeContainer();
    });

    testWidgets('the write settles only on the EA frame echoing its own requestId', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(enabled: false);
      await settle(tester);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);
      expect(find.text('Applying…'), findsOneWidget);

      // An unrelated broadcast must not settle it -- the EA re-broadcasts on
      // connect, and settling on that would clear a write still in flight.
      fake.emitEaConfig(enabled: false);
      await settle(tester);
      expect(find.text('Applying…'), findsOneWidget);

      final requestId = fake.sent.single['requestId']! as String;
      fake.emitEaConfig(enabled: true, requestId: requestId);
      await settle(tester);
      expect(find.text('Applying…'), findsNothing);

      disposeContainer();
    });

    testWidgets('an EA note about the write is surfaced', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(
        enabled: true,
        notes: ['gridBreakeven is enabled but both triggers are 0, so no leg will be moved; '],
      );
      await settle(tester);

      expect(find.textContaining('both triggers are 0'), findsWidgets);

      disposeContainer();
    });
  });
}
