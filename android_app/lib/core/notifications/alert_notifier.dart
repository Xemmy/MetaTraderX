import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../background/background_keepalive_service.dart';
import '../models/alert_rule.dart';
import '../models/basket_status.dart';
import '../models/market_regime.dart';
import '../models/tick.dart';
import '../settings/alert_rules_repository.dart';
import '../utils/alert_evaluator.dart';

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

/// Wires alert_evaluator.dart's pure functions into the TICK/MARKET_REGIME/
/// BASKET_STATUS broadcasts DashboardNotifier._handleMessage already
/// receives -- no new stream, no polling. One instance is shared across
/// every account this app is connected to; each hook is called once per
/// broadcast regardless of which account it came from, same as the rest of
/// DashboardNotifier's per-message handling.
class AlertEvaluationController {
  AlertEvaluationController({
    required AlertRulesNotifier rulesNotifier,
    required AlertNotificationService notificationService,
    required bool Function() alertsEnabled,
  })  : _rulesNotifier = rulesNotifier,
        _notificationService = notificationService,
        _alertsEnabled = alertsEnabled;

  final AlertRulesNotifier _rulesNotifier;
  final AlertNotificationService _notificationService;
  final bool Function() _alertsEnabled;

  void onTick(TickPayload tick) {
    if (!_alertsEnabled()) return;
    final price = (tick.bid + tick.ask) / 2;
    final now = DateTime.now();
    for (final rule in _rulesFor(tick.symbol, AlertRuleKind.priceCross)) {
      _apply(rule, evaluatePriceCross(rule: rule, currentPrice: price, now: now),
          message: '${rule.symbol} crossed ${rule.direction == AlertDirection.up ? "above" : "below"} ${rule.threshold}.');
    }
    for (final rule in _rulesFor(tick.symbol, AlertRuleKind.percentMove)) {
      _apply(rule, evaluatePercentMove(rule: rule, currentPrice: price, now: now),
          message: '${rule.symbol} moved ${rule.threshold}% ${rule.direction.label.toLowerCase()} from where the rule was set.');
    }
  }

  void onMarketRegime(MarketRegimeStatus regime) {
    if (!_alertsEnabled()) return;
    final now = DateTime.now();
    for (final rule in _rulesFor(regime.symbol, AlertRuleKind.trendFlip)) {
      _apply(rule, evaluateTrendFlip(rule: rule, currentDirection: regime.direction, now: now),
          message: '${rule.symbol} flipped ${rule.direction.label.toLowerCase()}.');
    }
  }

  /// [positions] is one account's full BASKET_STATUS.positions -- managed and
  /// unmanaged, both sides. A pnlThreshold rule watches the SYMBOL's whole
  /// net P&L (swap + commission included), not a single side, unlike the
  /// Phase 2 panel which deliberately keeps BUY/SELL and managed/unmanaged
  /// apart for display -- an alert threshold is a simpler "is this pair
  /// costing/making me X" trip-wire, not a per-leg breakdown.
  void onPositionsUpdated(List<BasketPosition> positions) {
    if (!_alertsEnabled()) return;
    final now = DateTime.now();
    // Keyed upper-case, and looked up the same way below, so this path
    // matches symbols exactly as case-insensitively as _rulesFor does for
    // price and trend rules. Keying on the raw spelling made a pnlThreshold
    // rule silently never fire on a case mismatch that a priceCross rule on
    // the same symbol would have survived.
    final netPnlBySymbol = <String, double>{};
    for (final position in positions) {
      final net = position.floatingPnl + position.swap + position.commission;
      netPnlBySymbol.update(position.symbol.toUpperCase(), (v) => v + net, ifAbsent: () => net);
    }
    for (final rule in _rulesFor(null, AlertRuleKind.pnlThreshold)) {
      final pnl = netPnlBySymbol[rule.symbol.toUpperCase()];
      if (pnl == null) continue;
      _apply(rule, evaluatePnlThreshold(rule: rule, currentPnl: pnl, now: now),
          message: '${rule.symbol} net P&L reached ${pnl.toStringAsFixed(2)}.');
    }
  }

  Iterable<AlertRule> _rulesFor(String? symbol, AlertRuleKind kind) {
    return _rulesNotifier.rules.where((r) {
      if (!r.enabled || r.kind != kind) return false;
      if (symbol == null) return true;
      return r.symbol.toUpperCase() == symbol.toUpperCase();
    });
  }

  void _apply(AlertRule rule, AlertEvaluationOutcome outcome, {required String message}) {
    // Nothing changed since the last evaluation -- skip the write so an
    // unchanging reading (price parked well away from every threshold)
    // doesn't churn AlertRulesRepository's SharedPreferences write on every
    // tick.
    if (outcome.conditionMet == rule.conditionMet && !outcome.fired) return;
    _rulesNotifier.applyEvaluation(
      rule.id,
      conditionMet: outcome.conditionMet,
      firedAt: outcome.fired ? DateTime.now() : rule.lastFiredAt,
      disable: outcome.fired && rule.oneShot,
    );
    if (outcome.fired) {
      unawaited(_notificationService.notifyRuleFired(rule, message));
    }
  }
}
