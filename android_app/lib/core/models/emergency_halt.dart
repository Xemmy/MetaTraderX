/// Mirrors the EA's EMERGENCY_HALT broadcast (Phase RISK: Account Capital
/// Protection): fired once by BridgeEA.mq5's CheckEquityKillSwitch the
/// instant equity falls below `peakEquity * (1 - maxDrawdownPercent/100)`.
/// By the time this arrives, the EA has already cancelled every pending
/// order and force-closed every position it owns, and will keep rejecting
/// new EXECUTE_ORDER/DEPLOY_STRATEGY_X commands until it's restarted --
/// this payload is purely informational, driving the Safety Lockout banner
/// (see chart_trading_provider.dart).
class EmergencyHaltStatus {
  const EmergencyHaltStatus({
    required this.reason,
    required this.equity,
    required this.peakEquity,
    required this.drawdownPercent,
    required this.maxDrawdownPercent,
    required this.timestamp,
  });

  factory EmergencyHaltStatus.fromJson(Map<String, dynamic> json) {
    return EmergencyHaltStatus(
      reason: json['reason'] as String? ?? 'MAX_DRAWDOWN',
      equity: (json['equity'] as num?)?.toDouble() ?? 0,
      peakEquity: (json['peakEquity'] as num?)?.toDouble() ?? 0,
      drawdownPercent: (json['drawdownPercent'] as num?)?.toDouble() ?? 0,
      maxDrawdownPercent: (json['maxDrawdownPercent'] as num?)?.toDouble() ?? 0,
      timestamp: json['timestamp'] as int? ?? 0,
    );
  }

  final String reason;
  final double equity;
  final double peakEquity;
  final double drawdownPercent;
  final double maxDrawdownPercent;
  final int timestamp;
}
