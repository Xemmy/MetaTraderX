import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/alert_rule.dart';

/// Persists the trader's price/trend alert rules to SharedPreferences --
/// device-local, not sensitive, same storage reasoning as
/// [WatchlistRepository]/[FeatureFlagsRepository].
class AlertRulesRepository {
  static const _rulesKey = 'alert_rules_v1';

  Future<List<AlertRule>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_rulesKey);
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final entry in decoded)
          if (entry is Map) AlertRule.fromJson(entry.cast<String, dynamic>()),
      ];
    } catch (_) {
      // Corrupt/foreign-shaped local state must never crash the Activity
      // tab -- fall back to no rules, same as a fresh install.
      return const [];
    }
  }

  Future<void> save(List<AlertRule> rules) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_rulesKey, jsonEncode([for (final rule in rules) rule.toJson()]));
  }
}

final alertRulesRepositoryProvider = Provider<AlertRulesRepository>((ref) => AlertRulesRepository());

/// Reactive alert-rule list. Same pattern as [watchlistProvider]: starts
/// empty, loads the persisted list asynchronously, and every mutation
/// updates state immediately while persisting in the background.
final alertRulesProvider = StateNotifierProvider<AlertRulesNotifier, List<AlertRule>>((ref) {
  return AlertRulesNotifier(ref.watch(alertRulesRepositoryProvider));
});

class AlertRulesNotifier extends StateNotifier<List<AlertRule>> {
  AlertRulesNotifier(this._repository) : super(const []) {
    _load();
  }

  final AlertRulesRepository _repository;

  /// Public read of the current rule list -- [AlertEvaluationController]
  /// reads this from outside the notifier hierarchy on every TICK/
  /// MARKET_REGIME/BASKET_STATUS broadcast, where `state` itself is
  /// framework-restricted to StateNotifier internals.
  List<AlertRule> get rules => state;

  Future<void> _load() async {
    state = await _repository.load();
  }

  void addRule(AlertRule rule) => _update([...state, rule]);

  void removeRule(String id) => _update(state.where((r) => r.id != id).toList());

  void setEnabled(String id, bool enabled) => _replaceById(id, (r) => r.copyWith(enabled: enabled));

  /// Applied by AlertEvaluator's caller after each evaluation pass: persists
  /// the edge-trigger state and, on an actual fire, [firedAt] and (for a
  /// one-shot rule) disarming it.
  void applyEvaluation(String id, {required bool conditionMet, DateTime? firedAt, bool disable = false}) {
    _replaceById(
      id,
      (r) => r.copyWith(
        conditionMet: conditionMet,
        lastFiredAt: firedAt,
        enabled: disable ? false : null,
      ),
    );
  }

  void _replaceById(String id, AlertRule Function(AlertRule) update) {
    final index = state.indexWhere((r) => r.id == id);
    if (index == -1) return;
    final updated = [...state];
    updated[index] = update(updated[index]);
    _update(updated);
  }

  void _update(List<AlertRule> next) {
    state = next;
    unawaited(_repository.save(next));
  }
}
