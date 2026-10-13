/// Lifecycle of a Max Lot ladder as the EA reports it.
enum MaxLotLadderState {
  /// Orders are placed; at least one position or limit order is still live.
  active('ACTIVE'),

  /// A ladder position closed (stop, take-profit, manual close or stop-out),
  /// so the EA cancelled every remaining limit order of the ladder.
  closed('CLOSED'),

  /// The EA refused the ladder before placing anything -- see
  /// [MaxLotLadderStatus.reason].
  rejected('REJECTED');

  const MaxLotLadderState(this.wireValue);
  final String wireValue;

  /// Unknown values read as [rejected]: a state this build doesn't recognise
  /// must not be shown as a live ladder.
  static MaxLotLadderState fromWireValue(String? value) =>
      values.firstWhere((s) => s.wireValue == value, orElse: () => rejected);
}

/// Mirrors the EA's MAX_LOT_LADDER_STATUS broadcast (mt5_ea/MaxLotLadder.mqh's
/// SendLadderStatus). Point-in-time: the bridge does not replay it to a client
/// that connects later, so this app only knows about ladders whose status
/// arrived during the current session.
class MaxLotLadderStatus {
  const MaxLotLadderStatus({
    required this.ladderId,
    required this.symbol,
    required this.state,
    required this.placed,
    required this.failed,
    required this.filled,
    required this.pending,
    required this.riskPercent,
    required this.killSwitchPaused,
    this.reason,
  });

  factory MaxLotLadderStatus.fromJson(Map<String, dynamic> json) {
    return MaxLotLadderStatus(
      ladderId: json['ladderId'] as String? ?? '',
      symbol: json['symbol'] as String? ?? '',
      state: MaxLotLadderState.fromWireValue(json['state'] as String?),
      placed: (json['placed'] as num?)?.toInt() ?? 0,
      failed: (json['failed'] as num?)?.toInt() ?? 0,
      filled: (json['filled'] as num?)?.toInt() ?? 0,
      pending: (json['pending'] as num?)?.toInt() ?? 0,
      riskPercent: (json['riskPercent'] as num?)?.toInt() ?? 0,
      killSwitchPaused: json['killSwitchPaused'] as bool? ?? false,
      reason: json['reason'] as String?,
    );
  }

  final String ladderId;
  final String symbol;
  final MaxLotLadderState state;

  /// Orders the EA placed: market fills plus limit orders the broker accepted.
  final int placed;

  /// Orders the broker refused while the ladder was being placed.
  final int failed;

  /// Ladder positions currently open.
  final int filled;

  /// Ladder limit orders still waiting.
  final int pending;

  /// 100 for Full, 50 for Half.
  final int riskPercent;

  /// True while this ladder holds the EA's equity kill-switch paused (Full
  /// ladders only).
  final bool killSwitchPaused;

  /// Why the EA refused the ladder, for [MaxLotLadderState.rejected].
  final String? reason;
}
