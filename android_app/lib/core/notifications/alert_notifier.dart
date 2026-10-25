import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../background/background_keepalive_service.dart';
import '../models/alert_fired.dart';
import '../models/alert_rule.dart';
import '../settings/alert_rules_repository.dart';

/// Posts a local (on-device) notification when an [AlertRule] fires.
///
/// Distinct from [BackgroundKeepAliveService], which owns exactly one
/// *persistent* foreground-service notification -- this posts a separate,
/// dismissible notification per firing rule, which is what
/// flutter_local_notifications is for and flutter_foreground_task is not.
/// Reuses [BackgroundKeepAliveService.ensureNotificationPermission] rather
/// than requesting the Android 13+ POST_NOTIFICATIONS permission a second
/// time through a second path.
class AlertNotificationService {
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings();
    await _plugin.initialize(const InitializationSettings(android: androidSettings, iOS: iosSettings));
    _initialized = true;
  }

  Future<bool> ensurePermission(BackgroundKeepAliveService keepAlive) => keepAlive.ensureNotificationPermission();

  Future<void> notifyRuleFired(AlertRule rule, String message) async {
    await _ensureInitialized();
    const androidDetails = AndroidNotificationDetails(
      'metatraderx_alerts',
      'Price and trend alerts',
      channelDescription: 'Fires when a price or trend alert rule you created triggers.',
      importance: Importance.high,
      priority: Priority.high,
    );
    const details = NotificationDetails(android: androidDetails, iOS: DarwinNotificationDetails());
    // Notification id derived from the rule id so a rule that fires again
    // (a repeating, non-one-shot rule) replaces its own previous
    // notification instead of piling up duplicates in the tray.
    await _plugin.show(rule.id.hashCode, '${rule.symbol} alert', message, details);
  }
}

final alertNotificationServiceProvider = Provider<AlertNotificationService>((ref) => AlertNotificationService());

/// The app's half of bridge-side alerts. Rules are evaluated on vps_bridge
/// (alerts/alertRuleStore.ts) against every TICK/MARKET_REGIME/BASKET_STATUS
/// it relays, whether or not this app is connected -- so an alert still
/// fires (via the bridge's Telegram/Discord channel) after the app has
/// disconnected to save battery. This controller only:
///  - builds the SYNC_ALERT_RULES snapshot DashboardNotifier sends on every
///    connect and every rule change ([syncPayload]),
///  - applies a live ALERT_FIRED (rule state + local notification), and
///  - applies ALERT_RULES_STATE, the bridge's catch-up after a sync.
class AlertSyncController {
  AlertSyncController({
    required AlertRulesNotifier rulesNotifier,
    required AlertNotificationService notificationService,
    required bool Function() alertsEnabled,
  })  : _rulesNotifier = rulesNotifier,
        _notificationService = notificationService,
        _alertsEnabled = alertsEnabled;

  final AlertRulesNotifier _rulesNotifier;
  final AlertNotificationService _notificationService;
  final bool Function() _alertsEnabled;

  /// The rule list to send. Empty while the Alerts feature is switched off,
  /// which clears the bridge's copy too -- otherwise a hidden feature would
  /// keep paging the trader on Telegram.
  List<Map<String, dynamic>> syncPayload() {
    if (!_alertsEnabled()) return const [];
    return [
      for (final rule in _rulesNotifier.rules)
        if (rule.isWireValid) rule.toWireJson(),
    ];
  }

  /// Symbols the EA must stream TICKs/regime readings for, or the bridge
  /// has nothing to evaluate these rules against. Folded into
  /// DashboardNotifier's SUBSCRIBE_SYMBOLS list.
  List<String> watchedSymbols() {
    if (!_alertsEnabled()) return const [];
    return [
      for (final rule in _rulesNotifier.rules)
        if (rule.enabled && rule.kind != AlertRuleKind.pnlThreshold) rule.symbol,
    ];
  }

  void onAlertFired(AlertFired fired) {
    _rulesNotifier.applyBridgeFire(fired.ruleId, firedAt: fired.firedAt, disabled: fired.disabled);
    if (!_alertsEnabled()) return;
    final rule = _rulesNotifier.rules.where((r) => r.id == fired.ruleId).firstOrNull;
    if (rule == null) return;
    unawaited(_notificationService.notifyRuleFired(rule, fired.message));
  }

  void onRulesState(List<AlertRuleBridgeState> bridgeRules) => _rulesNotifier.applyBridgeState(bridgeRules);
}
