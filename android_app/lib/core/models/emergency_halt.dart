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
    this.positionsHedged,
    this.positionsClosed,
  });

  factory EmergencyHaltStatus.fromJson(Map<String, dynamic> json) {
    return EmergencyHaltStatus(
      reason: json['reason'] as String? ?? 'MAX_DRAWDOWN',
      equity: (json['equity'] as num?)?.toDouble() ?? 0,
      peakEquity: (json['peakEquity'] as num?)?.toDouble() ?? 0,
      drawdownPercent: (json['drawdownPercent'] as num?)?.toDouble() ?? 0,
      maxDrawdownPercent: (json['maxDrawdownPercent'] as num?)?.toDouble() ?? 0,
      timestamp: json['timestamp'] as int? ?? 0,
      positionsHedged: (json['positionsHedged'] as num?)?.toInt(),
      positionsClosed: (json['positionsClosed'] as num?)?.toInt(),
    );
  }

  final String reason;
  final double equity;
  final double peakEquity;
  final double drawdownPercent;
  final double maxDrawdownPercent;
  final int timestamp;

  /// How many owned positions this trip froze with an opposite-side hedge
  /// instead of closing, versus how many it closed outright. Null on an EA
  /// build that predates killSwitch.preferHedgeOnTrip -- not 0, so the
  /// banner can tell "unknown" apart from "hedged none of them".
  final int? positionsHedged;
  final int? positionsClosed;
}

/// Mirrors the EA's SAFETY_LOCKOUT_CLEARED broadcast (BridgeEA.mq5's
/// SendSafetyLockoutCleared): confirms a RESET_SAFETY_LOCKOUT actually
/// unlatched the kill-switch. Kept around (not discarded like
/// [EmergencyHaltStatus] is on this event) purely for display -- "peak reset
/// from $X to $Y, protection is live again" -- since the reset itself is
/// already instant and needs no further action.
class SafetyLockoutResetInfo {
  const SafetyLockoutResetInfo({
    required this.equity,
    required this.peakEquity,
    required this.timestamp,
    this.previousPeakEquity,
  });

  factory SafetyLockoutResetInfo.fromJson(Map<String, dynamic> json) {
    return SafetyLockoutResetInfo(
      equity: (json['equity'] as num?)?.toDouble() ?? 0,
      peakEquity: (json['peakEquity'] as num?)?.toDouble() ?? 0,
      timestamp: json['timestamp'] as int? ?? 0,
      previousPeakEquity: (json['previousPeakEquity'] as num?)?.toDouble(),
    );
  }

  final double equity;

  /// The freshly re-seeded kill-switch base. The EA re-seeds from current
  /// equity, or (EA 4.48+) from the lower of balance and equity, so open
  /// profit is never part of it; the pre-halt base is discarded.
  final double peakEquity;
  final int timestamp;

  /// The high-water mark that was just discarded. Null against an EA build
  /// older than this field.
  final double? previousPeakEquity;
}
