import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/models/set_global_breakeven_trail.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/settings/widgets/breakeven_trail_section.dart';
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

  void emitEaConfig({Map<String, dynamic>? trail, String? requestId, List<String>? notes}) {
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
          if (trail != null) 'globalBreakevenTrail': trail,
          'activeRescues': 0,
          'persisted': true,
          if (requestId != null) 'requestId': requestId,
          if (notes != null) 'notes': notes,
          'timestamp': 1735689600000,
        },
        accountId: 'acct-1',
        timestamp: 1735689600000,
      ),
    );
  }

  void emitBasket({required bool breakevenEnabled, bool breakevenLocked = false}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          'totalFloatingPnl': 0.0,
          'breakevenEnabled': breakevenEnabled,
          'breakevenLocked': breakevenLocked,
          'positions': const [],
          'pendingOrders': const [],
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

/// The group as RescueHedge.mqh's SendEaConfig emits it. Seed = the MT5
/// Inputs defaults (off, 5 pips, distance 0, All legs).
Map<String, dynamic> _trail({
  bool enabled = false,
  double step = 5,
  double distance = 0,
  String coverage = 'ALL',
  List<String> settable = const ['enabled', 'stepPips', 'distancePips', 'coverage'],
}) => {
  'effective': {'enabled': enabled, 'stepPips': step, 'distancePips': distance, 'coverage': coverage},
  'seed': {'enabled': false, 'stepPips': 5, 'distancePips': 0, 'coverage': 'ALL'},
  'settable': settable,
  'bounds': {
    'stepPips': {'min': 0.1, 'max': 1000},
    'distancePips': {'min': 0, 'max': 10000},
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
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: BreakevenTrailSection())),
        ),
      ),
    );
    await settle(tester);
  }

  /// Stages a new distance through the edit dialog.
  Future<void> setDistance(WidgetTester tester, String value) async {
    await tester.tap(find.byTooltip('Edit distance'));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('be-trail-distance-field')), value);
    await tester.tap(find.text('Set'));
    await settle(tester);
  }

  Future<void> applyAndConfirm(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('be-trail-apply')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('be-trail-confirm')));
    await settle(tester);
  }

  SwitchListTile toggle(WidgetTester tester) =>
      tester.widget<SwitchListTile>(find.byKey(const ValueKey('be-trail-enabled')));

  SegmentedButton<BreakevenTrailCoverage> coverage(WidgetTester tester) =>
      tester.widget<SegmentedButton<BreakevenTrailCoverage>>(find.byKey(const ValueKey('be-trail-coverage')));

  testWidgets('keeps its title and says so when there is no connection', (tester) async {
    await pump(tester);
    expect(find.text('Trail Past Breakeven'), findsOneWidget);
    expect(find.textContaining('Not connected'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('names the older-EA case instead of offering controls it cannot keep', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig();
    await settle(tester);
    expect(find.textContaining('cannot keep trail settings'), findsOneWidget);
    expect(find.textContaining('3.90 or later'), findsOneWidget);
    expect(find.byKey(const ValueKey('be-trail-enabled')), findsNothing);
    disposeContainer();
  });

  testWidgets('shows what the EA reported, and which values override the MT5 Inputs', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail(enabled: true, step: 2.5, distance: 12.5, coverage: 'HALF'));
    await settle(tester);

    expect(toggle(tester).value, isTrue);
    expect(find.text('Overridden (MT5 Inputs: off)'), findsOneWidget);
    expect(find.text('Moves a stop again once it can gain 2.5 pips · MT5 Inputs: 5 pips'), findsOneWidget);
    expect(find.text('12.5 pips behind price, plus spread and fees · MT5 Inputs: 0 pips'), findsOneWidget);
    expect(coverage(tester).selected, {BreakevenTrailCoverage.half});
    expect(find.textContaining('MT5 Inputs: All legs'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('a distance of 0 is named as right behind price, not as "0 pips"', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail());
    await settle(tester);
    expect(find.text('Right behind price (spread and fees only)'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('a new distance is sent alone, only after confirmation, and settles on its requestId', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail(enabled: true));
    await settle(tester);

    await setDistance(tester, '-1');
    expect(find.textContaining('Must be between 0 and 10000'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('be-trail-distance-field')), '20');
    await tester.tap(find.text('Set'));
    await settle(tester);
    expect(find.text('1 change pending'), findsOneWidget);
    expect(find.textContaining('20 pips behind price, plus spread and fees · not applied yet'), findsOneWidget);
    expect(fake.sent, isEmpty, reason: 'a draft goes nowhere until Apply is confirmed');

    await tester.tap(find.byKey(const ValueKey('be-trail-apply')));
    await settle(tester);
    expect(find.textContaining('never loosens a stop'), findsOneWidget);
    expect(find.textContaining('kept after a restart'), findsOneWidget);
    expect(fake.sent, isEmpty);
    await tester.tap(find.byKey(const ValueKey('be-trail-confirm')));
    await settle(tester);

    final payload = fake.sent.single;
    expect(payload['globalBreakevenTrail'], {'distancePips': 20.0});
    expect(payload.keys, unorderedEquals(['requestId', 'globalBreakevenTrail']));
    expect(find.text('Applying…'), findsOneWidget);

    // An unsolicited frame (a Dashboard toggle's answer, say) is not this
    // write's confirmation.
    fake.emitEaConfig(trail: _trail(enabled: true));
    await settle(tester);
    expect(find.text('Applying…'), findsOneWidget);

    fake.emitEaConfig(trail: _trail(enabled: true, distance: 20), requestId: payload['requestId'] as String);
    await settle(tester);
    expect(find.text('Applying…'), findsNothing);
    expect(find.text('20 pips behind price, plus spread and fees · MT5 Inputs: 0 pips'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('refuses a step of 0 -- the throttle the step exists for would collapse', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail());
    await settle(tester);

    await tester.tap(find.byTooltip('Edit step'));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('be-trail-step-field')), '0');
    await tester.tap(find.text('Set'));
    await settle(tester);
    expect(find.textContaining('Must be between 0.1 and 1000'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('switch and All/Half stage together and go in one write; Discard drops them', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail());
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('be-trail-enabled')));
    await tester.tap(find.text('Half'));
    await settle(tester);
    expect(find.text('2 changes pending'), findsOneWidget);

    await tester.tap(find.text('Discard'));
    await settle(tester);
    expect(find.textContaining('pending'), findsNothing);
    expect(toggle(tester).value, isFalse);

    await tester.tap(find.byKey(const ValueKey('be-trail-enabled')));
    await tester.tap(find.text('Half'));
    await settle(tester);
    await applyAndConfirm(tester);
    expect(fake.sent.single['globalBreakevenTrail'], {'enabled': true, 'coverage': 'HALF'});
    disposeContainer();
  });

  testWidgets('a staged change the EA already runs stops counting as one', (tester) async {
    // The Dashboard's quick toggle writes the same EA state; its EA_CONFIG
    // answer can make a draft here a no-op without anyone touching this card.
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail());
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('be-trail-enabled')));
    await settle(tester);
    expect(find.text('1 change pending'), findsOneWidget);

    fake.emitEaConfig(trail: _trail(enabled: true));
    await settle(tester);
    expect(find.textContaining('pending'), findsNothing);
    expect(toggle(tester).value, isTrue);
    disposeContainer();
  });

  testWidgets('turning it off is named as such and sends only enabled:false', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail(enabled: true, distance: 10));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('be-trail-enabled')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('be-trail-apply')));
    await settle(tester);
    expect(find.text('Turn off Trail Past Breakeven?'), findsOneWidget);
    expect(find.textContaining('nothing is loosened'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('be-trail-confirm')));
    await settle(tester);
    expect(fake.sent.single['globalBreakevenTrail'], {'enabled': false});
    disposeContainer();
  });

  testWidgets('says so when the EA never confirms', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail());
    await settle(tester);

    await setDistance(tester, '15');
    await applyAndConfirm(tester);
    expect(find.text('Applying…'), findsOneWidget);

    await tester.pump(const Duration(seconds: 11));
    expect(find.textContaining('has not confirmed'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('states the base-lock dependency, and only claims its state once the EA reported it', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail(enabled: true));
    await settle(tester);
    // No BASKET_STATUS yet (nothing open): the switch's state is unknown, so
    // the line must not claim "off".
    expect(find.textContaining('Works only while Global Basket Breakeven is on'), findsOneWidget);

    fake.emitBasket(breakevenEnabled: false);
    await settle(tester);
    expect(find.textContaining('Global Basket Breakeven is off, so the trail does nothing yet'), findsOneWidget);

    fake.emitBasket(breakevenEnabled: true, breakevenLocked: true);
    await settle(tester);
    expect(find.textContaining('Global Basket Breakeven is on (locked)'), findsOneWidget);
    // And that its switch is not saved, unlike this card.
    expect(find.textContaining('starts from MT5\'s Inputs again whenever the EA restarts'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('shows the EA\'s note when it did not honour a value verbatim', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail(step: 0.1), notes: ['globalBreakevenTrail.stepPips 0.05 clamped to 0.10; ']);
    await settle(tester);
    expect(find.textContaining('stepPips 0.05 clamped to 0.10'), findsOneWidget);
    disposeContainer();
  });

  testWidgets('is read-only when this EA build accepts no changes', (tester) async {
    await pump(tester);
    fake.connect_();
    fake.emitEaConfig(trail: _trail(settable: const []));
    await settle(tester);
    expect(toggle(tester).onChanged, isNull);
    expect(coverage(tester).onSelectionChanged, isNull);
    expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.edit_outlined).first).onPressed, isNull);
    expect(find.textContaining('does not accept changes'), findsOneWidget);
    disposeContainer();
  });

  group('helpers', () {
    test('trimPips drops trailing zeros', () {
      expect(trimPips(5), '5');
      expect(trimPips(2.5), '2.5');
      expect(trimPips(0.1), '0.1');
      expect(trimPips(12.25), '12.25');
    });

    test('describeTrailDistance names 0 rather than printing "0 pips"', () {
      expect(describeTrailDistance(0), 'Right behind price (spread and fees only)');
      expect(describeTrailDistance(10), '10 pips behind price, plus spread and fees');
    });
  });
}
