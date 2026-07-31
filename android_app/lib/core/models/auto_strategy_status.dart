/// Mirrors the EA's AUTO_STRATEGY_STATUS broadcast (Dashboard Auto-Strategy
/// toggle): the EA's confirmed g_AutoStrategyActive state, sent once after
/// every ENABLE_AUTO_STRATEGY/DISABLE_AUTO_STRATEGY it processes. Reconciles
/// the Dashboard toggle's optimistic click with what the EA actually armed.
class AutoStrategyStatus {
  const AutoStrategyStatus({required this.active, required this.timestamp});

  factory AutoStrategyStatus.fromJson(Map<String, dynamic> json) {
    return AutoStrategyStatus(
      active: json['active'] as bool? ?? false,
      timestamp: json['timestamp'] as int? ?? 0,
    );
  }

  final bool active;
  final int timestamp;
}
