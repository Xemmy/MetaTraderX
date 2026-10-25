import 'dart:async';

import 'package:android_app/core/models/alert_fired.dart';
import 'package:android_app/core/models/alert_rule.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/notifications/alert_notifier.dart';
import 'package:android_app/core/settings/alert_rules_repository.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Bridge-side alerts: the app syncs rules to vps_bridge (which evaluates
/// them) and applies what comes back. The evaluation itself is tested in
/// vps_bridge/test/alertEvaluator.test.ts and alertRuleStore.test.ts.
class _RecordingNotificationService extends AlertNotificationService {
  final fired = <(String, String)>[];

  @override
  Future<void> notifyRuleFired(AlertRule rule, String message) async {
    fired.add((rule.id, message));
  }
}

class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final syncCalls = <List<Map<String, dynamic>>>[];
  final subscribeCalls = <List<String>>[];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendSyncAlertRules(List<Map<String, dynamic>> rules) {
    syncCalls.add(rules);
    return true;
  }

  @override
  bool sendSubscribeSymbols(List<String> symbols, {String? accountId}) {
    subscribeCalls.add(List<String>.of(symbols));
    return true;
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

AlertRule rule({
  String id = 'r1',
  String symbol = 'XAUUSD',
  AlertRuleKind kind = AlertRuleKind.priceCross,
  bool enabled = true,
  bool oneShot = false,
  double? anchorPrice,
  DateTime? lastFiredAt,
}) {
  return AlertRule(
    id: id,
    symbol: symbol,
    kind: kind,
    direction: AlertDirection.up,
    threshold: 2400,
    anchorPrice: anchorPrice,
    enabled: enabled,
    oneShot: oneShot,
    createdAt: DateTime(2026, 1, 1),
    lastFiredAt: lastFiredAt,
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  (AlertSyncController, AlertRulesNotifier, _RecordingNotificationService) harness(
    List<AlertRule> rules, {
    bool alertsEnabled = true,
  }) {
    final notifier = AlertRulesNotifier(AlertRulesRepository());
    for (final r in rules) {
      notifier.addRule(r);
    }
    final service = _RecordingNotificationService();
    final controller = AlertSyncController(
      rulesNotifier: notifier,
      notificationService: service,
      alertsEnabled: () => alertsEnabled,
    );
    return (controller, notifier, service);
  }

  group('AlertRule.toWireJson', () {
    test('carries the definition and the last fire, never the edge state', () {
      final json = rule(lastFiredAt: DateTime.fromMillisecondsSinceEpoch(5000)).toWireJson();
      expect(json, {
        'id': 'r1',
        'symbol': 'XAUUSD',
        'kind': 'priceCross',
        'direction': 'up',
        'threshold': 2400.0,
        'enabled': true,
        'oneShot': false,
        'cooldownSeconds': 300,
        'lastFiredAt': 5000,
      });
    });

    test('drops a non-positive anchor the bridge schema would reject', () {
      expect(rule(anchorPrice: 0).toWireJson().containsKey('anchorPrice'), isFalse);
      expect(rule(anchorPrice: 2390).toWireJson()['anchorPrice'], 2390);
    });
  });

  group('AlertSyncController', () {
    test('syncs every wire-valid rule, skipping one that would fail the whole snapshot', () {
      final (controller, _, _) = harness([rule(), rule(id: 'r2', symbol: 'A_SYMBOL_FAR_TOO_LONG')]);
      expect(controller.syncPayload().map((r) => r['id']), ['r1']);
    });

    test('syncs an empty list while the Alerts feature is off', () {
      final (controller, _, _) = harness([rule()], alertsEnabled: false);
      expect(controller.syncPayload(), isEmpty);
      expect(controller.watchedSymbols(), isEmpty);
    });

    test('watches enabled price/trend symbols only (P&L rules read positions)', () {
      final (controller, _, _) = harness([
        rule(),
        rule(id: 'r2', symbol: 'EURUSD', enabled: false),
        rule(id: 'r3', symbol: 'GBPUSD', kind: AlertRuleKind.pnlThreshold),
        rule(id: 'r4', symbol: 'USDJPY', kind: AlertRuleKind.trendFlip),
      ]);
      expect(controller.watchedSymbols(), ['XAUUSD', 'USDJPY']);
    });

    test('ALERT_FIRED records the fire, disarms a one-shot and notifies', () {
      final (controller, notifier, service) = harness([rule(oneShot: true)]);
      final at = DateTime.fromMillisecondsSinceEpoch(9000);
      controller.onAlertFired(
        AlertFired(ruleId: 'r1', symbol: 'XAUUSD', message: 'XAUUSD crossed above 2400.', firedAt: at, disabled: true),
      );
      expect(notifier.rules.single.enabled, isFalse);
      expect(notifier.rules.single.lastFiredAt, at);
      expect(service.fired, [('r1', 'XAUUSD crossed above 2400.')]);
    });
  });

  group('AlertRulesNotifier.applyBridgeState', () {
    test('catches up on a fire the app missed while closed', () {
      final (_, notifier, _) = harness([rule(oneShot: true)]);
      final at = DateTime.fromMillisecondsSinceEpoch(9000);
      notifier.applyBridgeState([AlertRuleBridgeState(id: 'r1', enabled: false, lastFiredAt: at)]);
      expect(notifier.rules.single.enabled, isFalse);
      expect(notifier.rules.single.lastFiredAt, at);
    });

    test('ignores a stale reply: no newer fire means the bridge cannot flip enabled', () {
      final (_, notifier, _) = harness([rule(lastFiredAt: DateTime.fromMillisecondsSinceEpoch(9000))]);
      notifier.applyBridgeState([
        AlertRuleBridgeState(id: 'r1', enabled: false, lastFiredAt: DateTime.fromMillisecondsSinceEpoch(9000)),
      ]);
      expect(notifier.rules.single.enabled, isTrue);
    });

    test('writes nothing when nothing changed, so a sync reply cannot loop', () {
      final (_, notifier, _) = harness([rule()]);
      final before = notifier.rules;
      notifier.applyBridgeState([const AlertRuleBridgeState(id: 'r1', enabled: true)]);
      expect(identical(notifier.rules, before), isTrue);
    });
  });

  test('ALERT_RULES_STATE parsing skips malformed entries', () {
    final rules = AlertRuleBridgeState.listFromPayload({
      'rules': [
        {'id': 'r1', 'enabled': false, 'lastFiredAt': 5},
        {'enabled': true},
        'junk',
      ],
    });
    expect(rules.single.id, 'r1');
    expect(rules.single.lastFiredAt, DateTime.fromMillisecondsSinceEpoch(5));
  });

  group('DashboardNotifier', () {
    late _FakeWebSocketService fakeService;
    late DashboardNotifier dashboard;
    late AlertRulesNotifier rules;
    late _RecordingNotificationService notifications;

    setUp(() {
      fakeService = _FakeWebSocketService();
      final (controller, notifier, service) = harness([rule()]);
      rules = notifier;
      notifications = service;
      dashboard = DashboardNotifier(fakeService, alertSync: controller);
    });

    tearDown(() async {
      dashboard.dispose();
      await fakeService.disposeFake();
    });

    test('syncs rules and watches their symbols on every connect', () async {
      fakeService._status.add(WebSocketConnectionStatus.connected);
      await Future<void>.delayed(Duration.zero);
      expect(fakeService.syncCalls.single.map((r) => r['id']), ['r1']);
      expect(fakeService.subscribeCalls.last, contains('XAUUSD'));
    });

    test('a rule change resyncs and rewatches', () {
      rules.addRule(rule(id: 'r2', symbol: 'EURUSD'));
      dashboard.onAlertRulesChanged();
      expect(fakeService.syncCalls.single.map((r) => r['id']), ['r1', 'r2']);
      expect(fakeService.subscribeCalls.last.toSet(), {'XAUUSD', 'EURUSD'});
    });

    test('routes ALERT_FIRED and ALERT_RULES_STATE to the controller', () async {
      fakeService._msgs.add(const BridgeBroadcastMessage(
        type: MessageType.alertFired,
        payload: {'ruleId': 'r1', 'symbol': 'XAUUSD', 'message': 'hit', 'firedAt': 7000, 'disabled': false},
        timestamp: 0,
      ));
      fakeService._msgs.add(const BridgeBroadcastMessage(
        type: MessageType.alertRulesState,
        payload: {
          'rules': [
            {'id': 'r1', 'enabled': true, 'lastFiredAt': 8000},
          ],
        },
        timestamp: 0,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(notifications.fired, [('r1', 'hit')]);
      expect(rules.rules.single.lastFiredAt, DateTime.fromMillisecondsSinceEpoch(8000));
    });

    test('an ALERTS_ error from the bridge is not surfaced as order feedback', () async {
      fakeService._msgs.add(const BridgeErrorMessage(code: 'ALERTS_UNAVAILABLE', timestamp: 0));
      await Future<void>.delayed(Duration.zero);
      expect(dashboard.state.lastOrderFeedback, isNull);
    });
  });
}
