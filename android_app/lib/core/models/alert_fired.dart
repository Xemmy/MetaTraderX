/// Bridge-side alert payloads (vps_bridge's schemas/types.ts
/// AlertFiredPayload / AlertRulesStatePayload). Rules are evaluated on the
/// bridge, not on this device -- see alert_notifier.dart.
library;

/// One alert rule firing, pushed live as ALERT_FIRED.
class AlertFired {
  const AlertFired({
    required this.ruleId,
    required this.symbol,
    required this.message,
    required this.firedAt,
    required this.disabled,
  });

  final String ruleId;
  final String symbol;
  final String message;
  final DateTime firedAt;

  /// A one-shot rule disarmed itself by firing.
  final bool disabled;

  factory AlertFired.fromJson(Map<String, dynamic> json) {
    return AlertFired(
      ruleId: json['ruleId'] as String,
      symbol: json['symbol'] as String? ?? '',
      message: json['message'] as String? ?? '',
      firedAt: DateTime.fromMillisecondsSinceEpoch((json['firedAt'] as num).toInt()),
      disabled: json['disabled'] as bool? ?? false,
    );
  }
}

/// The bridge's view of one rule after a SYNC_ALERT_RULES merge.
class AlertRuleBridgeState {
  const AlertRuleBridgeState({required this.id, required this.enabled, this.lastFiredAt});

  final String id;
  final bool enabled;
  final DateTime? lastFiredAt;

  factory AlertRuleBridgeState.fromJson(Map<String, dynamic> json) {
    final lastFiredMs = json['lastFiredAt'] as num?;
    return AlertRuleBridgeState(
      id: json['id'] as String,
      enabled: json['enabled'] as bool? ?? true,
      lastFiredAt: lastFiredMs == null ? null : DateTime.fromMillisecondsSinceEpoch(lastFiredMs.toInt()),
    );
  }

  /// ALERT_RULES_STATE's `rules` list. Malformed entries are skipped rather
  /// than failing the whole frame.
  static List<AlertRuleBridgeState> listFromPayload(Map<String, dynamic> payload) {
    final rules = payload['rules'];
    if (rules is! List) return const [];
    return [
      for (final entry in rules)
        if (entry is Map && entry['id'] is String) AlertRuleBridgeState.fromJson(entry.cast<String, dynamic>()),
    ];
  }
}
