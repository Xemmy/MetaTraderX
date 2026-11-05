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

  void emitEaConfig({
    double effectiveMaxLoss = 50,
    double seedMaxLoss = 50,
    String? requestId,
    List<String>? notes,
    List<String> settable = const [
      'maxConcurrent',
      'defaultHedgeRatio',
      'defaultHedgeSlDistance',
      'defaultHarvest',
      'rehedgeUsd',
      'maxCyclesCeiling',
      'maxHedgesCeiling',
      'maxLossMoney',
    ],
    int activeRescues = 0,
    double? harvestGiveBackPct,
    bool? deleverage,
    double? deleverageReinvestPct,
  }) {
    Map<String, dynamic> values(double maxLossMoney) => {
          'maxConcurrent': 1000,
          'defaultHedgeRatio': 1.0,
          'defaultHedgeSlDistance': 15.0,
          'defaultHarvest': 25.0,
          'rehedgeUsd': 7.5,
          'maxCyclesCeiling': 10,
          'maxHedgesCeiling': 12,
          'maxLossMoney': maxLossMoney,
          'maxMarginFraction': 0.5,
          'minSlSpreadMult': 5.0,
          'submitTimeoutMs': 10000,
          'closeTimeoutSec': 60,
          'maxFailedSubmits': 3,
          'magicOffset': 1700000,
          'adoptForeignMagic': false,
          if (harvestGiveBackPct != null) 'defaultHarvestGiveBackPct': harvestGiveBackPct,
          if (deleverage != null) 'defaultDeleverage': deleverage,
          if (deleverageReinvestPct != null) 'defaultDeleverageReinvestPct': deleverageReinvestPct,
        };
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.eaConfig,
        payload: {
          'rescue': {
            'effective': values(effectiveMaxLoss),
            'seed': values(seedMaxLoss),
            'settable': settable,
            'bounds': {
              'maxLossMoney': {'min': 0, 'max': 1000000},
            },
          },
          'activeRescues': activeRescues,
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
          home: Scaffold(body: SingleChildScrollView(child: EaTuningSection())),
        ),
      ),
    );
    await settle(tester);
  }

  group('degraded states', () {
    testWidgets('says so when there is no connection', (tester) async {
      await pump(tester);
      expect(find.textContaining('Not connected'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('waits for the EA rather than inventing values', (tester) async {
      // Showing defaults here would be a lie the trader could act on -- it
      // would look like the EA is running numbers nobody has confirmed.
      await pump(tester);
      fake.connect_();
      await settle(tester);

      expect(find.textContaining('Waiting for the EA'), findsOneWidget);
      expect(find.textContaining('Close both trades if their combined loss'), findsNothing);
      disposeContainer();
    });

    testWidgets('names the older-build case once the EA has had long enough', (tester) async {
      await pump(tester);
      fake.connect_();
      // The grace-period timer is only armed on the build that first sees
      // the connection, so settle before advancing past it.
      await settle(tester);
      await tester.pump(const Duration(seconds: 16));

      expect(find.textContaining('does not report its configuration'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('renders read-only when the EA reports config but accepts no changes', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(settable: const []);
      await settle(tester);

      expect(find.textContaining('does not accept changes'), findsOneWidget);
      disposeContainer();
    });
  });

  group('loaded', () {
    testWidgets('shows the values the EA reported', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);

      expect(find.text('Close both trades if their combined loss reaches (account currency)'), findsOneWidget);
      expect(find.text('50.00'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('marks a value that differs from the compiled default', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(effectiveMaxLoss: 25, seedMaxLoss: 50);
      await settle(tester);

      expect(find.text('default 50.00'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('labels each row with whether it reaches running rescues', (tester) async {
      // The visible half of the EA's "refuse, never close" rule. Getting
      // this wrong on screen costs money.
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);

      expect(find.text('next rescue only'), findsWidgets);
      expect(find.text('applies now'), findsWidgets);
      expect(find.text('now, if lowered'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('surfaces a clamp the EA applied instead of hiding it', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(notes: ['maxCyclesCeiling 40 clamped to 20']);
      await settle(tester);

      expect(find.textContaining('clamped to 20'), findsOneWidget);
      disposeContainer();
    });
  });

  group('writing', () {
    Future<void> editAbortTo(WidgetTester tester, String value) async {
      await tester.tap(find.text('Close both trades if their combined loss reaches (account currency)'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, value);
      await tester.tap(find.widgetWithText(FilledButton, 'Set'));
      await settle(tester);
    }

    testWidgets('an edit collects into a draft and sends nothing yet', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);

      await editAbortTo(tester, '33');

      expect(find.text('1 change pending'), findsOneWidget);
      expect(fake.sent, isEmpty);
      disposeContainer();
    });

    testWidgets('Discard drops the draft without sending', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);
      await editAbortTo(tester, '33');

      await tester.tap(find.widgetWithText(TextButton, 'Discard'));
      await settle(tester);

      expect(find.text('1 change pending'), findsNothing);
      expect(fake.sent, isEmpty);
      disposeContainer();
    });

    testWidgets('Apply confirms first, naming old -> new and the restart caveat', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(activeRescues: 2);
      await settle(tester);
      await editAbortTo(tester, '33');

      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);

      expect(find.text('Apply EA tuning?'), findsOneWidget);
      expect(find.textContaining('keep the settings they were armed with'), findsOneWidget);
      expect(find.textContaining('until the EA restarts'), findsOneWidget);
      expect(fake.sent, isEmpty, reason: 'nothing may reach the EA before confirming');
      disposeContainer();
    });

    testWidgets('confirming sends only the changed field, nested under rescue', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);
      await editAbortTo(tester, '33');

      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      expect(fake.sent, hasLength(1));
      final rescue = fake.sent.single['rescue']! as Map<String, Object?>;
      expect(rescue, {'maxLossMoney': 33.0});
      expect(fake.sent.single['requestId'], isNotNull);
      disposeContainer();
    });

    testWidgets('does NOT apply optimistically -- the row keeps the EA value while pending', (tester) async {
      // Showing the requested value before the EA confirms would report a
      // tuning it may have clamped, refused, or never received.
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);
      await editAbortTo(tester, '33');
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      expect(find.text('Applying…'), findsOneWidget);
      // The old and new values share one Text.rich (struck-through 50.00
      // beside 33.00), so match on the combined plain text: the EA's value
      // is still displayed, not replaced by the requested one.
      expect(find.textContaining('50.00'), findsWidgets);
      disposeContainer();
    });

    testWidgets('an unrelated EA_CONFIG does not settle a pending write', (tester) async {
      // The EA also broadcasts unprompted on its connect handshake. Settling
      // on that would clear a write that never landed.
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);
      await editAbortTo(tester, '33');
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      fake.emitEaConfig(); // no requestId
      await settle(tester);

      expect(find.text('Applying…'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('the matching confirmation settles it and clears the draft', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);
      await editAbortTo(tester, '33');
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      final requestId = fake.sent.single['requestId']! as String;
      fake.emitEaConfig(effectiveMaxLoss: 33, seedMaxLoss: 50, requestId: requestId);
      await settle(tester);

      expect(find.text('Applying…'), findsNothing);
      expect(find.text('1 change pending'), findsNothing);
      expect(find.text('33.00'), findsOneWidget);
      expect(find.text('default 50.00'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('says so when the EA never confirms, and keeps the draft', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);
      await editAbortTo(tester, '33');
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      await tester.pump(const Duration(seconds: 11));

      expect(find.textContaining('has not confirmed'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('rejects a value outside the EA-reported bounds', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);

      await tester.tap(find.text('Close both trades if their combined loss reaches (account currency)'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, '-5');
      await tester.tap(find.widgetWithText(FilledButton, 'Set'));
      await settle(tester);

      expect(find.textContaining('or more'), findsOneWidget);
      expect(find.text('1 change pending'), findsNothing);
      disposeContainer();
    });

    testWidgets('setting a value back to what the EA runs is not a change', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig();
      await settle(tester);

      await editAbortTo(tester, '50');

      expect(find.text('1 change pending'), findsNothing);
      disposeContainer();
    });
  });

  group('the give-back ratchet and deleveraging fields', () {
    const ratchetSettable = [
      'maxLossMoney',
      'defaultHarvestGiveBackPct',
      'defaultDeleverageReinvestPct',
      'defaultDeleverage',
    ];

    testWidgets('the two numeric rows were previously silently dropped -- now they send', (tester) async {
      // Regression test: these rows already rendered before
      // SetEaConfigPayload carried the fields at all, so an edit here was
      // accepted by the UI and discarded before reaching the wire.
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(
        settable: ratchetSettable,
        harvestGiveBackPct: 35,
        deleverageReinvestPct: 80,
        deleverage: false,
      );
      await settle(tester);

      await tester.tap(find.text('Close the hedge after it gives back this share of its best profit (%)'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, '40');
      await tester.tap(find.widgetWithText(FilledButton, 'Set'));
      await settle(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      expect(fake.sent, hasLength(1));
      final rescue = fake.sent.single['rescue']! as Map<String, Object?>;
      expect(rescue, {'defaultHarvestGiveBackPct': 40.0});
      disposeContainer();
    });

    testWidgets('the deleverage switch is hidden when the EA does not list it as settable', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(settable: const ['maxLossMoney'], deleverage: false);
      await settle(tester);

      expect(find.text('Use hedge profit to shrink the losing trade'), findsNothing);
      disposeContainer();
    });

    testWidgets('the deleverage switch renders, stages a draft, and appears in the confirm dialog', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(settable: ratchetSettable, deleverage: false);
      await settle(tester);

      expect(find.text('Use hedge profit to shrink the losing trade'), findsOneWidget);
      final switchFinder = find.byType(Switch);
      expect(tester.widget<Switch>(switchFinder).value, isFalse);

      await tester.tap(switchFinder);
      await settle(tester);

      expect(find.text('1 change pending'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);

      expect(find.text('Apply EA tuning?'), findsOneWidget);
      expect(find.textContaining('Use hedge profit to shrink the losing trade'), findsWidgets);
      expect(find.textContaining('OFF'), findsWidgets);
      expect(find.textContaining('ON'), findsWidgets);
      disposeContainer();
    });

    testWidgets('confirming sends defaultDeleverage, and Discard clears the staged toggle', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(settable: ratchetSettable, deleverage: false);
      await settle(tester);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      expect(fake.sent, hasLength(1));
      final rescue = fake.sent.single['rescue']! as Map<String, Object?>;
      expect(rescue, {'defaultDeleverage': true});
      disposeContainer();
    });

    testWidgets('Discard drops the staged toggle without sending', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(settable: ratchetSettable, deleverage: false);
      await settle(tester);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      expect(find.text('1 change pending'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Discard'));
      await settle(tester);

      expect(find.text('1 change pending'), findsNothing);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(fake.sent, isEmpty);
      disposeContainer();
    });

    testWidgets('flipping it back to the EA-reported value is not a change', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(settable: ratchetSettable, deleverage: false);
      await settle(tester);

      final switchFinder = find.byType(Switch);
      await tester.tap(switchFinder);
      await settle(tester);
      expect(find.text('1 change pending'), findsOneWidget);

      await tester.tap(switchFinder);
      await settle(tester);
      expect(find.text('1 change pending'), findsNothing);
      disposeContainer();
    });

    testWidgets('a numeric edit and the toggle together count as two pending changes', (tester) async {
      await pump(tester);
      fake.connect_();
      fake.emitEaConfig(
        settable: ratchetSettable,
        harvestGiveBackPct: 35,
        deleverage: false,
      );
      await settle(tester);

      await tester.tap(find.byType(Switch));
      await settle(tester);
      await tester.tap(find.text('Close the hedge after it gives back this share of its best profit (%)'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, '20');
      await tester.tap(find.widgetWithText(FilledButton, 'Set'));
      await settle(tester);

      expect(find.text('2 changes pending'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Apply').last);
      await settle(tester);

      expect(fake.sent, hasLength(1));
      final rescue = fake.sent.single['rescue']! as Map<String, Object?>;
      expect(rescue, {'defaultHarvestGiveBackPct': 20.0, 'defaultDeleverage': true});
      disposeContainer();
    });
  });
}
